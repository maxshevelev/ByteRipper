# The film on a BIOS in two chips: the voice-over

Made from `narration-segments.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.


## Scene 0

Sometimes the BIOS is stored on two chips. The dump then comes as two files, of eight and sixteen megabytes.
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

Now the image can be edited as a whole. We open the UEFI Structure again.
The tree now has the BIOS region as well.
Next we open FIT Table from the same menu.
Here is microcode eight zero six D one, revision forty-four, from twenty twenty-two.
A right-click on the row, then Replace Microcode.
The catalogue has revision fifty-eight, from twenty twenty-five.
The microcode is replaced, and so is its backup copy in the Top Swap area.
The FIT table now shows revision fifty-eight.
The changes are marked in red, and all of them are on the second chip.

## Scene 4

What is left is a file for each chip. We open the list of segments again.
Only segment S one has changed, so only the second chip needs flashing.
The Save All as Separate Files button writes each segment to a file of its own.
The result is two files, of eight and sixteen megabytes.
The files are saved, one for each chip.

## Closing card

Byte Ripper.
It joins the files of two chips, edits the image as a whole and saves a file for each chip. For Windows, macOS and the browser.
