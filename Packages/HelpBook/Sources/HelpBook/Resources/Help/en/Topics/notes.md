# Annotations

> Short notes on places in a file — made by the user or by a connected agent — drawn over the bytes and listed in a window of their own.

@covers window.notes
@covers menu.offset.note
@covers menu.offset.open-note
@covers panel.code.annotate
@covers window.notes.edit
@covers panel.uefi.annotate-node
@covers menu.window.notes
@covers toolbar.notes

An annotation is a title and a note about a place in a file: what the bytes are, or what was found there. It is drawn over the bytes whenever its file is on screen — in a tab, or in a fragment panel — as a dashed outline with a light tint; when the pointer reaches the outline, the title and the note are shown at once — on the outline only, so they never cover the bytes inside it. Right-clicking a byte that lies in annotations offers **Open Annotation “…”** for each of them, the innermost first: the **Annotations** window opens with that card selected, and **Back** in its toolbar returns to the dump. Annotations made by hand are drawn in green, those made by an agent ([[topic:agent|Working with an Agent]]) in violet.

An annotation belongs to the file, not to the window. It is kept when the file closes and drawn again in the hex dump when the file is opened. An annotation on a document that was never saved goes with that document. Every other annotation is kept until it is removed. Annotations are stored locally on this Mac and come back at the next launch. They can be a convenient alternative to **Open Recent**, with the places of interest in those files marked.

## Making an annotation

Select the bytes, right-click inside the selection and choose **Add Annotation…**. Enter a title — a few words saying what the bytes are — and, if needed, a note under it, then click **Add**. The **Annotations** window then opens to show the new card; this is a step of the navigation history, and **Back** in its toolbar returns to the bytes the annotation was made on. In a fragment panel the annotation goes to the file the part came out of: at the same bytes where the part keeps the file's addresses, otherwise in the part's own bytes, where it is shown when that part is opened again.

A node of **UEFI Structure** is annotated the same way: right-click its row and choose **Add Annotation…**; the title starts as the node's name. The annotation is about the node, not only about its bytes: a node inside a compressed section, or an entry of a Lenovo LENV block stored encoded, is kept in the bytes it decompresses or decodes to, and its card shows the codecs as badges.

## The Annotations window

The annotations belong to ByteRipper, not to a window, so they are listed in one place: the **Annotations** window. **Window ▸ Annotations**, or the **Annotations** button in the toolbar after **Segments**, opens it as a tab of the window the command is given in, beside the dumps' tabs; open elsewhere, it moves there. There is one such window. Its tab shows the annotations' icon before the name. Its toolbar is the one the dumps' tabs have, without the buttons for differences, the pane arrangement and the minimap; what acts on a dump is unavailable there, and **Back** and **Forward** move between this window and the places it was come to from. It is there with no annotation in it too, and then says how to make one; it can be closed and opened again at any time. The annotations are kept while it is closed.

When an agent annotates a place while the window is closed or another tab is in front, the toolbar's **Annotations** button shows a round badge, violet as the agent's annotations are, with the number of annotations not yet looked at. The badge goes when the window is brought forward; an annotation made while it is in front is counted as seen.

The window shows every annotation, in every file, open or not, as cards in as many columns as the window is wide. A card is drawn as the annotation is over the dump, in the colour of whoever made it; an agent's card has the agent's plug icon before its title, and a card made by hand a pencil. A click on the pencil opens the title and the note for editing; **Save** keeps the change, and the place stays as it was. A card holds:

- the title, with a ✕ on the card's corner;
- the file, after a dot: filled while the file is open, hollow while it is not;
- the node of **UEFI Structure** the place lies in, after its parent, as the Contents search results name it — a link that shows the place. A place in decompressed or decoded bytes has badges with the codecs the bytes came through — `LZMA`, `XOR C0` — before it, as the header of a fragment panel shows them. A node name too long for the line continues on the next one, under its own start. In a file with no firmware tree the addresses are shown instead;
- the whole note;
- the annotations it is about — a pointer and its target, a checksum and what it covers — each a link to its card. Over the dump they are listed after the note, under **Related Annotations:**.

The newest card comes first and has a **New** tag on its top edge — a card made while the window is open at once, one made while it is closed or behind another tab when the window is shown. The tags go when the window is left for another tab, closed or minimised.

A card can be dragged to another place with the mouse.

A click selects a card. **⇧**-click selects the cards from the one last clicked to the one clicked, in the cards' order; **⌘**-click adds a card to the selection or takes it out; **⌘A** selects every card; the arrow keys move the selection. A click with **⇧** or **⌘** only selects: on a link, the pencil or the ✕ it does nothing else. A double-click on a card, or **Return**, brings its file forward — or opens it in a new tab — and selects the place, as a step of the navigation history ([[topic:navigation|Moving Around]]): **Back** in that tab returns to the **Annotations** window. In a firmware image **UEFI Structure** opens beside the dump at the node the place is in, as a click on a Contents search result does. A place in decompressed or decoded bytes opens in a fragment panel of those bytes, with the place selected and **UEFI Structure** in that panel open to the node that holds it.

An annotation can also be on a place in a module's code — a function, one instruction, or an entry under **Code**: a type, a table, a group of variables, a peripheral — rather than on bytes. It is made in the code panel: right-click a row of the list or an instruction in the listing and choose **Add Annotation…**; an agent makes one with its `annotate` tool. Its card shows a **Code** badge and the place as module, function and instruction, and a double-click opens the module's code panel over the dump at that place. In the code panel the note is shown at the place: a mark beside the name in the list, the note's title at the end of the instruction's row, and the note as a comment above the C. An annotation on an entry under **Code** is tied to the entry's name: after the entry is renamed the annotation stays in the **Annotations** window but is no longer shown in the code. The note belongs to the dump the module is in; the same module in another dump shows it too, since its code is the same.
The ✕ on a card removes that annotation; **Delete** removes the selected cards. The cards after a removed one move up to close the gap. Relations to a removed annotation go with it. **⌘Z** puts the cards last removed back where they stood, with their relations, and **⇧⌘Z** removes them again; this lasts while ByteRipper runs, not past a restart.
