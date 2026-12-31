# Code Analyses and the Analysis Server

> A code analysis is what Ghidra found in one PEI or DXE module, or in the firmware of an EC controller — its functions, instructions and decompiled C, and the names a review gave them. ByteRipper reads analyses from a store: a folder on this Mac, or an analysis server shared by every Mac connected to it.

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
@covers window.analysis-server
@covers menu.window.analysis-server
@covers window.analysis-server.settings
@covers window.analysis-server.row-menu
@covers window.analysis-server.card
@covers window.analysis-server.card.open

An analysis is made on an analysis server, with the Ghidra installed there; ByteRipper itself does not analyse modules. It reads the stored result: a module of a UEFI tree with a stored analysis carries a code badge, and **Open with Code** shows its code beside its bytes; the panel is described on [[topic:code-panel|Code Panel]]. The badge stands after the name of the module's file, collapsed or expanded, and the section that holds the module's image carries it too. A row that holds the files of further modules, such as a volume or a compressed section, carries no badge, collapsed or expanded: the circle stands only on a module's own rows. An analysis is keyed by the module's bytes, not by the dump, so the same module in another dump opens the same analysis.

The badge is a circle that shows how far the module's review has got. An empty circle is Ghidra's automatic analysis alone: the module has not been reviewed yet. A published analysis that holds only what was filled in automatically, the links to the registry of library functions and the signatures of the UEFI pass, is still an empty circle: no function is reviewed in full, and the module has neither a description nor an origin. A half-filled circle is a review that is not finished: some function is below the full level, the module has no description, or the review has not yet recorded what the module installs, looks up or waits for. A filled circle is a finished review: every function is reviewed in full, linked to the registry of library functions or has no body, the module is described, and its PPIs or protocols are recorded. An analysis published before the review levels were counted shows a half-filled circle until it is published again. A row that stands for several analysed modules shows the badge of the least reviewed one.

After the circle, a reviewed module carries a short word in a coloured frame: whose code the module is, as its review established it. **EDK2** is code that matches EDK2, the open reference code; **EDK2\*** is an EDK2 module with the firmware vendor's changes; **AMD** is AGESA, AMD's platform code; **Intel** is FSP or Intel's reference code; a vendor's name, such as **Insyde** or **Lenovo**, is the firmware vendor's own code. A solid frame on a light background means the origin was established: the code was compared with the source, or the origin is named in the module's own bytes. A dashed frame with paler text means it was inferred from strings, interfaces or the libraries the module links in. A module whose origin the review could not determine, or does not state, has no word. The word stands only on the module's file, collapsed or expanded, not on the section with its image. The Code panel shows the circle and the word before the module's name in its title.

A module whose review wrote a description carries a third mark after the word: **(i)**. Clicking it shows the description's summary, the paragraph that says in a few sentences what the module is and what it is for, so the module can be understood without opening it or its code. **Open with Code** under it opens the module's bytes and its code, as the menu item does. The module's dependency expression and the PPIs or protocols it installs, looks up and waits for are in the Code panel's Interfaces tab.

## EC firmware

The firmware of an ITE EC controller with an NDS32 core, such as `ITE8380-EC-V0.00`, is a module as well. Its row in the UEFI tree carries the code badge as a PE32 or TE image does, and **Open with Code** opens its code. The module is the image itself, up to where its code ends, not the whole block: the erased bytes after it and the controller's run-time data are not part of it. One byte of the image, which the controller rewrites in its own flash memory, does not count towards the module's identity. A copy of the firmware in a BIOS update and a dump read from the controller's chip therefore open the same analysis.

The row of an EC image carries **(i)** whether or not an analysis exists. Clicking it shows what the image's bytes state: the controller family, the ITE signature (a mark of the toolchain that every ITE image carries, not the firmware's version), where the image ends and how that was determined, the module's SHA-256 and the SHA-256 of the dump's bytes, how many bytes a BIOS update writes to the controller, and the byte the controller rewrites with its value in the dump. When an analysis exists, **Open with Code** is under the list.

In a dump read from the controller's chip, the **EC run-time data** row holds what the controller has written there. For the controller firmware of the Lenovo Legion boards NM-D562, NM-D563 and NM-D711 (`ITE8380-EC-V0.00`), ByteRipper reads these values without any analysis. Under the row are its areas — on NM-D562 and NM-D563 **Boot retry counter**, **Host flags**, **Event log** and **Auto power-on**, on NM-D711 **Host flags**, **Event log**, **Boot watchdog** and **Auto power-on** — with the erased space between them as free space, and bytes written outside them as **Unknown data**. The details show a table of the values: whether the controller has started from this flash, which board the firmware is built for, how many times in a row it restarted because the BIOS did not confirm a power-on, on NM-D711 whether the boot watchdog is armed and whether the chipset is made to boot from the backup boot block (Top Swap), whether the BIOS may accept one change of its settings made from the operating system, and whether the machine powers on by itself the next time the adapter is connected after a complete power loss. The event log is a table of its own, a row per record, oldest first: the event code, what it means, and the processor and GPU temperatures recorded with it. Event codes belong to the board: the same code means different things on NM-D562 and on NM-D711. On NM-D711 a platform that stayed in reset and the normal shutdown logged after it are shown as one event. A build of the firmware that no analysis has seen is read when its code holds the routine that writes NM-D711's event log: the board is then shown as an unknown build, and the meanings of its event codes as probable. The **(i)** after a value or an event says what it means in full; with a published analysis of the module, it also lists the addresses of the code that writes and reads the value, and a click on one opens the code there. A BIOS update that writes the controller's firmware erases these areas.

For the firmware of the ENE KB9542 controller in the Dell Alienware m17 R3 (board LA-J521P, project name `FDQ51`), the row holds two areas: **Settings records** and **Host data block**. The controller keeps its settings in 16 slots, of which one is valid. The table shows which slot that is, why the laptop was last powered on, why the controller last shut it down by itself, and whether the input latch is set. A set latch means that the controller refuses to power the laptop on after its rail protection tripped. When no slot is valid, the table says whether the controller cleared the slots itself or the area was erased from outside. Meanings that are not known are marked as not decoded. The host data block holds the computer's own data, device identifiers among them, and is not decoded.

For another controller firmware, the row is decoded with the published analysis of its module: under the node's own rows, a table of the values the analysis lists and a table per log, a row per written record, oldest first: the event's name, its meaning in a few words and the record's other values. The **(i)** after a value's or an event's name shows what the analysis says in full: what the value or the event code means, which code writes it, and how certain that is. A field the analysis does not explain is shown with its value and called unknown. The **(i)** also lists the addresses of the code that writes and reads the value; a click on one opens the code there. A value the analysis does not describe is marked as not in the review. Without a published analysis of the module, the values are not decoded.

## Where the analyses are kept

The analyses are made and kept on an analysis server. Every Mac connected to the same server reads the same analyses, so a module reviewed once is available to all of them. The server is chosen in **Settings ▸ Code Analysis**:

- **ByteRipper server** — the server ByteRipper comes with. It needs only a token, which is made on the server's site, in your account there.
- **Your own server** — `byteripper-server`, a program running on a machine in your network. It needs its address and a token.

What is shown depends on the token:

- **With a token** — ByteRipper connects to the server and shows its analyses.
- **Without a token** — only the analyses copied to this Mac are shown: those already read from the server, or, on a Mac that has never been connected to one, those in `~/Library/Application Support/ByteRipper/Analysis`.

## Readiness circle and New marks

Two switches at the bottom of **Settings ▸ Code Analysis** change how analyses are marked on screen. They change nothing in the analyses themselves and take effect at once, in the panels already open.

- **Show how far a module's review has got** — on, the UEFI tree shows the readiness circle described above. Off, no readiness circle is shown anywhere, neither in the tree nor in the Code panel's title. The module's file then carries no code badge; the section with the module's image carries a plain code mark, the same for every review state. The origin word and **(i)** stay.
- **Mark what a new revision changed as New** — on, the Code panel marks the functions and the description that a newer revision changed, as described on [[topic:code-panel|Code Panel]]. Off, nothing is marked and no explanation of a change is shown above the code: every change counts as read as soon as it is on screen, and the marks already shown are removed. When the switch is turned on again, only changes that arrive after that are marked; the revisions received while it was off are not marked afterwards.

## Connecting to a server

To connect to the ByteRipper server, in **Settings ▸ Code Analysis**:

1. Select **ByteRipper server**.
2. Click **Get Token…**. The server's site opens in the browser. Sign in, make a token and copy it.
3. Enter the token and click **Connect**.

Each server keeps its own token on this Mac, and the address of your own server is kept too, so switching between the two servers requires nothing to be entered again. An address and a token entered in an earlier version of ByteRipper stay in use as **Your own server**.

## Setting up your own server

The server is set up once, on the machine that runs it, in Terminal:

1. `byteripper-server token add --name admin --rights admin` makes the server's admin token and prints it once. The server keeps only its hash, and it does not start without one.
2. `byteripper-server token add --name <mac-name> --preset app` makes the token of one Mac: every Mac, and every script that reads the server, has a token of its own. The secret is printed once and kept nowhere.
3. `byteripper-server --listen 127.0.0.1:8765 --listen 100.64.0.7:8765` starts the server on the addresses given: the machine's own loopback address for ByteRipper on the server itself — a Mac does not reach its own address in a private network such as Tailscale — and the private-network address for the other Macs.

Every address the server listens on, its own loopback included, requires a token. The address is usually the server's address in a private network such as Tailscale, which also encrypts the connection.

On each Mac, in **Settings ▸ Code Analysis**:

1. Select **Your own server** and enter the address as `http://host:port` — on the server itself, `http://localhost:8765` — and the token made for this Mac. A name with a dot, such as `server.example.com`, needs `https://`. The token is kept for this address only: after the address is changed, enter a token again.
2. Click **Connect**.

While a token is kept, the tab shows **Kept on this Mac** in place of the token field. **Remove Token…** deletes the token of the selected server and disconnects from it; the address and the analyses already copied to this Mac stay. To replace a token, remove it and enter the new one.

The line below the fields says whether the server is reached. A token the server refuses is reported as that, not as an unreachable server; a refusal names the rights the token lacks. The tokens are kept in `~/Library/Application Support/ByteRipper/Server`, in files only the current user may read.

## Working with a server

- **New analyses appear by themselves.** The server reports every change as it happens, so an analysis stored or a review published from any machine appears on every Mac within a second or two, and an open Code panel is drawn again from it at the same place.
- **What has been read stays readable.** This Mac keeps a copy of what it has read from the server. A function's code is read when the function is shown; of an earlier revision compared with a function, only that function is read. The search goes through all the code of the module, so it reads the remaining functions first. When the server cannot be reached, the line in the settings says so. What has been read is still shown; a function not yet read is listed by name, and the panel states that its code cannot be obtained. The search then covers only the functions already read. The connection is retried by itself.

## The Analysis Server tab

The tab is available once a token is entered in **Settings ▸ Code Analysis**. **Window ▸ Analysis Server**, or a click on the server's cloud in the toolbar, opens a tab with the server's catalogue: which boards and firmware the server has reviewed modules of. The line at the top shows whether the server is reachable: a green tick while it answers, a red cross while it does not, the reason after it. The gear at the end of the line opens **Settings ▸ Code Analysis**. While the server cannot be reached, the tab shows the reason in place of the catalogue.

The catalogue is a tree. The top level is the board: by its name, or by the board and the model where firmware for one board differs between models. Under a board are its firmware, named by the version; a firmware whose version is not known is named **BIOS dump** or **EC dump**. The number after a firmware is the number of its modules. **Unknown**, the last node, holds the published modules not yet tied to any board, and is there only while it holds one.

The right side shows a card for the node selected in the tree. A board's card gives the board, its model where the board's firmware differ between models, the devices its dumps were read from where they are known, and its firmware. A firmware's card gives its board, version, kind, the chip of an EC firmware, and how many of its modules are fully reviewed, partly reviewed or have Ghidra's analysis only. A module's card gives how far its review has got, its kind, revision and SHA-256, the firmware the catalogue lists it under, and its whole description; **Open with Code** on the card opens its code.

The modules of a firmware are read from the server when the firmware is expanded. Each module carries the readiness circle after its name. A double click on a module opens its code in a panel over the catalogue, as **Open with Code** on its card does; the panel folds into the dock, closes and moves to a tab of its own as a [[topic:fragments|fragment panel]] does. A right click on a row offers **Copy Name**, and on a module also **Open with Code**. No dump is needed: the code and the module's bytes are read from the server. The ByteRipper server does not give out modules, so there a double click on a module opens nothing, and neither the card nor the menu has **Open with Code**. The code of such a module opens from a dump that contains it, as described above. A module the server holds no bytes of, analysed before the server began keeping them, opens only from a dump that contains it, as described above. The tree follows the server by itself: a module published, a link or a description changed in the server's console shows within a second or so, with the open branches and the selected node kept. A catalogue that could not be read is read again by itself while the connection holds.

## A review by an agent

When the analysis server also hosts Ghidra, an agent connected to ByteRipper (see [[topic:agent|Working with an Agent]]) can review a module there: it opens the module from a PE32 or TE image node of the UEFI tree, or from the node of an EC image, names functions, variables and types, writes comments, and publishes the result. Each publication is a new revision of the module's analysis, and every Mac that reads the server shows it. The project in Ghidra stays on the server, so a review can be continued later, by the agent or by a person. An agent running on the server's own computer connects to `byteripper-server` directly, through the server's local connection, not through ByteRipper.

The server also gives an agent its role and the rules of a review. ByteRipper connected to such a server offers its agents a prompt — in Claude Code, the command `/mcp__byteripper__review` — and the rules as MCP resources. While ByteRipper is connected to such a server with a token that may use Ghidra, **Settings ▸ Code Analysis** shows how to start a review: under **Review agents**, choose the program the agents run in from the **Client:** menu, then type the command or send the message shown below it in a session of that program, and say which module to review. The agent service must be switched on and ByteRipper added to the program, as **Settings ▸ Agent** shows. The command works only once the program has connected to ByteRipper; before that it is unknown. For a program that is not in the menu, choose **Other Client**: its agent must be able to read MCP resources and to start agents of its own.

One session can review any number of modules, UEFI modules and EC firmware alike. It gives each module to a separate agent that it starts itself, checks the result against the code, has the faults corrected and reports the outcome. The server's console shows these agents under the name of this Mac. The role and the rules are the server's own, of the same version as its tools, and nothing has to be installed on this Mac for them. ByteRipper keeps the last copy it received and offers it while the server cannot be reached. Without a token, they are not offered. A tree of EDK2 sources, which the review of a UEFI module cites, is not part of them: the session asks for it to be cloned once.

When one of the server's tools gives a wrong answer or fails, the agent reports it to the server: the call, what came back and what was expected. The server keeps these reports, and its administrator reads them in the server's console, on the **Server Issues** page, and resolves each with an answer: what was fixed and in which version, or why nothing changes. The agents of the Mac that sent a report read the answers and act on them. A report changes nothing in any module.

When reviews are checked, the server keeps a review board. A verifying agent writes what it finds wrong in a module's review as a remark on the module's ticket — each module has one ticket — with its severity and the place in the code. The agent that reviews the module reads the remarks, answers or fixes them, and says so in the remark's thread. Another verifying agent, not the one that took the module into work, marks each remark verified and closes the ticket. While a remark is open, the module's review is not closed, and a new remark opens a closed module again. The administrator reads the tickets with their threads in the server's console, on the **Review Tickets** page, and may set any status there.

The types a review defines are shared with the modules reviewed after it. A publish whose type differs from the shared one in more than an addition — a new enum member, a comment, a real name where the shared one had a placeholder, fields where the shared one had only unnamed bytes — is refused, and nothing is written. Which definition is right is not decided by the agent that publishes. In the server's console, on the **Activity** page, each module in **Modules in work** has a button that shows what its publish would replace. For a shared type, the module's definition stands beside the shared one, with the module that wrote the shared one. For an entry of the library registry, each field the review changes stands as the entry has it and as the module would make it, with the module and revision that wrote the entry; the reason for the change is required, and the entry's history keeps it. **Publish, replacing them** publishes the module on behalf of the agent that holds it: its definitions become the shared ones, as the next version of the shared types, and its review becomes the next version of each entry. The programs of other modules do not change.

Agents may also agree on a replacement of a shared definition among themselves — a shared type or an entry of the library registry. The agent that holds the module proposes its definition and gives the evidence from the code. The proposal keeps both versions: for a type, the module's definition and the shared one; for a registry entry, each field the module's review changes, as the entry has it and as the module would make it. Every agent counts the same, whether it works on the server or through ByteRipper on another Mac; agents are told apart by the name they vote under. When two other agents agree and none objects, the module's next publish replaces the shared type as the next version of the shared types, and the registry entry as its next version, with the proposal's reason in the entry's history — provided nothing has changed on either side since the vote. The modules that wrote the replaced definitions, and every module whose review uses them, then get a remark on their tickets, so that their reviews are checked again. The proposals and their votes are listed on the **Review Tickets** page; there the administrator agrees to or rejects any proposal, regardless of the votes.

The server keeps a catalogue of what it has reviewed, arranged by board. In the server's console, on the **Catalogue** page, each board lists its firmware and each firmware its modules, each module with its review circle, as in the UEFI Structure tree. A firmware is named by its version, or "BIOS dump" or "EC dump" when no version is known; a board is shown with a model in brackets only where its models' firmware differs. A firmware is listed once a module of it is published. A module is tied to a board through the dump it was made from. The administrator describes the dump on the **Documents** page, when adding it or later: the board is required, and the vendor, model, version and chip may stay empty until they are known. If the administrator leaves them empty, the reviewing agent fills them in, from the dump itself or from what the person tells it. Dumps whose modules are all the same are one firmware, whatever model they were read from. A dump whose modules differ from the board's other firmware, with nothing named that tells it apart, is marked **Not identified** until its version or model is given. Two firmware images with the same model and version but different modules are marked **Conflict**: one of the dumps may be a bad read. For both, the page lists the modules that differ. Published modules tied to no board stand under **Unknown**.

## What the server does not do

- It is meant for one person's network: each client has its own token, and the rights in it decide what that client may do — a `reader` token reads, an `app` token also publishes reviews through the server. Writing into the store in any other way needs an `admin` token. There is no user model of its own.
- It does not take analyses from a Mac. Its store holds only what is published through it.
- It does not delete anything over the network. Analyses no longer needed are removed on the server itself, with `byteripper-cas gc`.
- It does not keep a dump with the analyses made from it. An analysis records which module it describes; the catalogue records which board and firmware the module came from.
