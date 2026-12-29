# The film "Change an entry in a compressed section": the voice-over

## The protection

The drivers and the logo are stored compressed in the bios. To replace one, the section has to be unpacked first.
Before editing, check the protection. The Boot Guard profile here is zero, and the section is outside the protected ranges. It can be changed.

## The driver

Start with a driver. On the left is the board's dump with bios one seventeen, on the right, bios one eighteen for the same board.
In the new version, the N V M e drive driver is four kilobytes larger. Move only that one.
Open the decompressed module from the new version and copy all of it. Then open the same module in the board's dump.
The new module is longer, so choose Paste Insert.
Click the Modified button. The program enlarges the volume inside the section, compresses the section again and recomputes the checksums.

## The free space

After compression, the section is only three hundred and thirty-one bytes larger. They come from the free space at the end of the volume.
There is plenty here: more than one and a half megabytes. That is not always so. Before a replacement, check how much free space the volume has.
If the new data does not fit, the program tries stronger compression. If that is not enough, it refuses to write and leaves the dump unchanged.

## Undo and save

The whole write is undone in one step.
Save the result to a new file. Keep the original dump, so that you can go back to it.

## The logo

Pictures are replaced the same way. Find the logo the laptop shows at power on. The program displays the picture itself.
Prepare your own. It has the same format and the same size.
Copy all of it, open the decompressed node and paste the new picture over the old one.
Click the Modified button again. The section is recompressed, and the protected ranges stay untouched.
The same node now holds the new logo. This bios has logos for other screen resolutions too, and they are replaced the same way.

## Closing card

ByteRipper.
It unpacks a section, replaces a driver or a picture and writes the result back to the dump. For Windows, mac O S and the browser.
