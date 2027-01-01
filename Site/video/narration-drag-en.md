# The film on files, panes and tabs with the mouse: the voice-over

Made from `narration-drag.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.


## Scene 0

This dump was read before the laptop was put back together. Then the board was powered on and its BIOS settings were changed. What changed in the firmware?
Let's compare the dumps from before and after, using only the mouse and without opening a single menu.

## Scene 1

Take both files at once and drop them into the window. They open side by side and are already being compared.
Only a couple of kilobytes out of sixteen megabytes differ, too little to find by eye. Press Next Difference.
The BIOS did not overwrite the old Setup record. It marked that record as deleted and added a new one in the same NVRAM area.

## Scene 2

Now we restore the factory settings and read the dump again. Drag the third file in, and the program shows what can be done with it.
Insert at Start, Append at End, or Replace Current File. Here we need the replacement.
The settings are back to factory, but the dump is not what it was: the reset was written as a new record too. That is why dumps of one board almost always differ in NVRAM.

## Scene 3

Now the clean BIOS from the manufacturer's site. Drop it on the New Tab strip at the top, and it opens in a new tab.
Both of the board's dumps stay in the first one. Every tab has its own pair of panes.

## Scene 4

Now let's compare the board's dump with the clean BIOS. They are in different tabs, and that is no obstacle.
Take the pane by its header and hold it over the other tab. The tab opens by itself.
Let go over the free half. Both dumps are side by side, with the differences already marked.
The pane moves with its edits and its history. If you prefer the other order, swap the panes with the same movement.

## Scene 5

A tab can be pulled out into a window of its own, for example on a second monitor. The pair of dumps stays open in it.
Three dumps compared, the clean BIOS opened beside them, and not a single menu.

## The end

ByteRipper.
Opens and compares dumps and arranges them across tabs with one movement of the mouse. For Windows, macOS and the browser.
