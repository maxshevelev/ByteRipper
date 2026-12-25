# The Smart Search film: the voice-over

Made from `narration-search.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.
The lines are written as the voice says them: abbreviations in their spoken form (N-V-RAM, goo-id); the screen and the captions keep the written one.

## Opening

Search in Byte Ripper does more than match bytes. It finds the encoding of a text by itself, reads goo-ids and masks, looks inside compressed and encoded modules, and remembers your queries.

Let's go from the simple to the advanced.

## Scene 1

The Find button opens the find bar.

We type the maker's name, Lenovo.

Four matches. Each is marked in the dump and on the minimap to the right, so you can see where in the image the text lies.

## Scene 2

Firmware stores text in more than one way. N-V-RAM variable names, for example, are stored in U-T-F sixteen, two bytes for every character.

That is why the find bar has a Smart Search button. It is on by default, and the program finds the encoding by itself.

We type the variable's name as it is, SecureBoot.

Found. The program tried the encodings and matched it in U-T-F sixteen little-endian. The encoding field shows which one.

The text column shows the reason. A zero byte stands between the letters.

Smart Search can be turned off with a click on this button. Then the program searches only in the encoding chosen in the field.

Next to it is the Case Sensitive button. It is off by default, so upper and lower case are treated alike. Turn it on, and the program finds the text only with exactly that case.

## Scene 3

Now a goo-id. Paste it as the specification or the E.D.K. two sources write it.

In the image, the first three fields of a goo-id are stored with their bytes reversed. The program allows for that and finds the goo-id where it really lies.

Bytes you do not know in advance are written as two question marks.

The mask two-four, any byte, four-dee, four-nine finds the dollar-D-M-I signature.

## Scene 4

With several matches, it helps to see them all at once. The Search Results button opens the list.

A click on a row takes the dump to that place.

## Scene 5

So far we have searched the bytes of the file. But a dump also has a U-E-F-I structure of regions, volumes and modules. The U-E-F-I Structure panel has a search of its own, by a node's name or its goo-id.

We look for the SetupUtility module.

SetupUtilityApp comes first, since its name matches too. The arrow goes to the next match.

This is the module we want. It sits in a compressed section, and the program opened every branch down to it.

## Scene 6

Next, something an ordinary hex editor's search cannot do.

We search the dump for Boot Menu, a line of the BIOS setup.

Not found, in any encoding. That is expected: the module that holds this text is compressed, so the text is not in the file's bytes.

We switch the tree search to Contents. Now the program searches what the nodes hold, decompressed data included.

Two matches. The L-Z-M-A badge means the text was found inside a compressed section.

A double click opens the node's decompressed data in a fragment panel, with the match already selected.

## Scene 7

The same works for encoded data. In Lenovo dumps the serial number is kept in a L-E-N-V block, and that block's bytes are encoded.

So a search of the dump does not find the serial number.

In Contents mode the search finds it, with an X-O-R badge.

We pick the result. On the right is the value of the serial number. In the dump, the same bytes are selected as they are stored, encoded.

A double click on the result opens the node's decoded data in a fragment panel, where the serial number reads as plain text.

## Scene 8

The program remembers your queries. The magnifier's menu in the find bar lists the recent ones, each with the encoding it was found in.

Pick one, and it runs again at once.

## Scene 9

A query you need again and again can be kept as a pattern, under a name you choose.

We call it dollar-D-M-I signature, and click Add.

The pattern is now in the search menu.

Settings hold all your patterns. There you can rename them, put them in order and export them.

## Scene 10

If you work on more than one computer, the pattern library can be shared between them.

The Move button keeps the library in a folder you choose. We choose a folder that OneDrive, Dropbox, Google Drive or iCloud Drive syncs.

This folder already holds the patterns of a second computer. We merge.

The list now holds our own patterns and the second computer's. Each computer writes its own file to the folder and reads the others.

From then on the sync runs by itself. A pattern saved on one computer appears on the other as soon as the service syncs the folder, and works in the search at once.

## Closing card

Byte Ripper. Text in any encoding, hex and goo-ids, in the dump and inside compressed and encoded modules. Search history and a shared pattern library. For Windows, macOS and the browser.
