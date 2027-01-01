# The film on finding DMI areas and copying them: the voice-over

Made from `narration-dmi.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.


## Scene 0

The serial number, the model and the Windows key are stored in the firmware. Every manufacturer has its own place and format for them.
ByteRipper finds them by itself. If the dump holds the board's data, a DMI button appears on the panel.
One click, and the program shows the serial number and the Windows key. In this dump they are encoded, so a text search will not find them.

## Scene 1

The same button works in ASUS, Acer, HP, Huawei, Panasonic and Apple dumps.
The button's name and the data format change. What you do stays the same.

## Scene 2

Now a practical case. On the left is the board's dump, on the right a clean BIOS for the same model. It does not hold this board's serial number.
The Acer DMI button leads to the board's data. Select the whole area.
In the Edit menu, choose Copy to Other Pane.
The bytes are written into the clean BIOS at the same addresses. The rest of the file has not changed.

## Scene 3

This works for any selected area, not only DMI. Select it with the mouse or enter its addresses.
The whole operation can be undone in one step.
Before copying, make sure the area is at the same address in both dumps.

## The end

ByteRipper.
Finds the board's data in dumps of seven manufacturers and copies it into a clean BIOS. For Windows, macOS and the browser.
