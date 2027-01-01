# The film on a BIOS in two chips: the voice-over

Made from `narration-segments.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.


## Scene 0

Sometimes the BIOS is stored on two chips. The dump may then consist of two files, for example of eight and sixteen megabytes.
We open the first chip's file and look at its structure: the Tools menu, UEFI Structure.
This file holds only the descriptor and the M-E region. The BIOS region is on the second chip.

## Scene 1

We append the second file to the first: the File menu, Append File.
The result is one image of twenty-four megabytes.
From the eight-megabyte mark on, the image holds the contents of the second chip.
In the dump each segment has its own colour.
On the minimap, the segments are the coloured bars on the right.
A bar lights up under the pointer. This is the first chip, eight megabytes.
And this is the second chip: its address range, its size and its file name.

## Scene 2

The program remembers which file the bytes came from. The list is in the Segments menu.
Segments S zero and S one: each has its address, its size and its source file.

## Scene 3

The joined image now works like any other dump. Every tool sees it as a whole.
The UEFI Structure now has the BIOS region as well. It can be checked and explored.
In the FIT table you can replace a microcode or add one.
Search works across the whole image too, both chips at once.
Say we have made a change. It is marked in red, and it is on the second chip.

## Scene 4

What is left is a file for each chip. We open the list of segments again.
Only segment S one has changed, so only the second chip needs flashing.
Any segment can be saved on its own: right-click it and choose Save Segment.
Or you can save all the segments at once, each to its own file, with the button at the bottom.
The result is two files, of eight and sixteen megabytes.
The files are saved, one for each chip.

## Closing card

Byte Ripper.
It joins the files of two chips, edits the image as a whole and saves a file for each chip. For Windows, macOS and the browser.
