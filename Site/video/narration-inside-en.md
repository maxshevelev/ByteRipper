# The film on what is inside a dump: the voice-over

Made from `narration-inside.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.


## Scene 0

What is inside a firmware dump? Byte Ripper takes it apart into regions, volumes, modules and sections, and shows that structure as a tree.
Let's open a sixteen-megabyte BIOS dump.
The tree opens with the UEFI Structure command in the Tools menu.
The top level holds the regions of the image: the descriptor, M-E and BIOS.
Let's open the BIOS region. It holds volumes and data areas.
Each node shows its type and subtype, so you can see at once what the data is.

## Scene 1

Every node is tied to its bytes. Let's select a volume.
The dump goes straight to where it starts.
The volume's header is marked in yellow.
Its body is marked in teal.
On the minimap at the right, a bracket marks the volume. It shows where the volume lies in the dump and how much room it takes.
Let's select another volume.
The bracket is now lower and shorter. This volume lies nearer the end of the dump, and it is smaller than the first.

## Scene 2

You can also go the other way, from the bytes to a node. We search the dump for the text Lenovo Certificate.
Found. But which node does it belong to?
The Show the node under the caret in the tree button answers that.
The tree opens down to that node. It is P-K, the Secure Boot platform key.
Now another place, a text from the Intel video BIOS.
The same command is in a byte's context menu.
It is the Intel-GOP-V-B-T file, which holds the Intel video BIOS table, the graphics settings.

## Scene 3

Many modules in a dump are stored compressed. This icon on a section means its contents are compressed.
Let's open the section. The program has decompressed it right in the tree.
The bar on the left marks the nodes the file holds compressed.
The decompressed body can be opened in a panel of its own.
The L-Z-M-A badge shows that the panel holds decompressed data.

## Scene 4

A fragment panel works like a dump of its own. It has a UEFI Structure too, for the fragment.
The decompressed volume holds dozens of modules. In the dump, compression hid them.
Zones and addresses here count from the fragment's start.
Let's minimize the panel. It does not close but stays in the dock at the bottom of the window.

## Scene 5

Some data is encoded. The Lenovo D-M-I button finds the store of the board's data.
The padlock on the L-E-N-V block means it is stored encoded.
Its text cannot be read in the file's bytes.
Let's open the block decoded.
The X-O-R badge shows how the block was encoded.
Now the text can be read.
Let's select an entry. The board's serial number lights up in the bytes.
The next entry is the machine type and model.
And this is the Windows key. Its value, too, can be read right in the bytes.

## Scene 6

Both panels are open now, and their pills sit in the dock.
A click on a pill in the dock switches between them.
You can drag a panel by its header to see what is beneath it.
Let go, and the panel comes back.
A click outside the panel minimizes it.
The dump is back on screen, and the panels stay in the dock.

## Closing card

Byte Ripper. Regions, volumes and modules as a tree, every node in the bytes and on the minimap, compressed and encoded data in fragment panels. For Windows, macOS and the browser.
