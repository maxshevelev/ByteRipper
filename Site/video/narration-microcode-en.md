# The microcode film: the voice-over

Made from `narration-microcode.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.


## Scene 0

Microcode is a set of fixes for the processor, loaded by the firmware at every start. Byte Ripper adds, updates and removes microcodes right in the dump, and corrects the fit table itself.
We start by adding one. The fit table shows the microcodes already in the firmware.
The Add Microcode button opens the catalogue of Intel microcodes.
The filter Only C-P-U-I-Ds in this image keeps the microcodes for processors the firmware already supports.
We need one for another processor, so we clear the filter. The search takes a C-P-U-I-D, a model or an S-spec.
For the processor marked S-R-J-eight-F, the right microcode is A-oh-six-five-two.
We pick it and add it.
The program refuses: the microcode area is eighty-seven kilobytes short. The dump is left unchanged.

## Scene 1

First, we make room. The first microcode in the table is for C-P-U-I-D nine-oh-six-E-A.
The list shows the processors with this C-P-U-I-D. If the board has another processor, this microcode is not needed.
We remove the first microcode from the context menu.
The microcode is removed, and the three after it move up.
There is room now, and the fit table has been corrected.

## Scene 2

We open Add Microcode once more.
The same search and the same microcode, A-oh-six-five-two.
Now there is room, and the microcode is added.
The ranges protected by Boot Guard and by the vendor are left untouched.
The new microcode is in the fit table.

## Scene 3

Now an update. An orange arrow next to a microcode means the catalogue has a newer revision.
We replace the nine-oh-six-E-D microcode from the context menu.
The catalogue has revision one-oh-four, and the dump holds F-A.
The microcode is replaced.
A tick in place of the arrow: the catalogue has nothing newer.

## Scene 4

Every change shows on the minimap. In Overview, the changed stretch is red.
Drag along the minimap, and the dump scrolls to the changed bytes.
Until the file is saved, the changed bytes stay red.
In Local, each changed byte can be seen.

## Scene 5

Every operation can be undone with Undo in the Edit menu.
The update is undone: revision F-A again.
We undo the addition.
And the removal of the first microcode.
The first microcode is back in the table.
The dump is as it was: no red on the minimap.

## Closing card

Byte Ripper.
It adds, updates and removes microcodes. It corrects the fit table itself, and every step can be undone. For Windows, macOS and the browser.
