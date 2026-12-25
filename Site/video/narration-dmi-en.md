# The film on the serial number and the Windows key: the voice-over

Made from `narration-dmi.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.


## Scene 0

The board serial number and the Windows key are written into the firmware, but every manufacturer stores them its own way. Byte Ripper finds this data in dumps from many manufacturers.
We open a dump, then the UEFI Structure tree from the Tools menu.
When the program finds the board's data, a D-M-I button appears on the panel.

## Scene 1

We start with Lenovo. The Lenovo D-M-I button leads to the board's data.
It is kept in the BIOS region, between the E-C firmware and N-V-RAM. The minimap shows exactly where.
This is the board serial number. In the dump it is stored encoded.
And this is the Windows key.

## Scene 2

ASUS has its own button too. It is called ASUS D-M-I.
The data is in the G-P-N-V store. It holds the current entries and old copies of them.
The M-F-G-zero entry holds the serial numbers.
The O-A three-zero entry holds the Windows key.

## Scene 3

Next comes Acer, with the Acer D-M-I button.
The board's data takes an eight-kilobyte area among unused bytes.
Here is the system serial number.
And this is the board serial number. There is no Windows key in this area.

## Scene 4

Acer keeps the Windows key apart. We find it with a pattern search.
Two question marks in the pattern stand for any byte.
The byte one-D gives the key's length, twenty-nine characters, and two-D is the dash after the first five.
One match. It is this machine's Windows key.
Where is it kept? The Show the node under the caret in the tree button tells.
The key lies in the M-S-D-M Table area, near N-V-RAM.

## Scene 5

This dump holds one more key. It lies in the compressed L-Z-M-A section with the BIOS modules.
We open its decompressed body.
The section's contents open in a fragment panel.
We run the same search, now in the decompressed section.
The program finds a key, but it is not this machine's key. It is Acer's placeholder.
It is the same in every Acer dump checked and in a clean BIOS.

## Scene 6

HP has its own button too. It is called HP D-M-I.
The data is kept in N-V-RAM, in the H-P-MUD variable.
Here is the serial number.
Beside it are the S-K-U, the C-T number, the model and the U-U-I-D.

## Scene 7

For Huawei, the button is Insyde D-M-I, because this BIOS is built on Insyde code.
The records form a log, and new ones are added after the old.
This is an old record of the serial number, marked as replaced.
And this is the serial number record in force.
The Windows key is kept next to it, in the M-S-D-M Table area.

## Scene 8

For Panasonic, the button is Panasonic D-M-I.
The data lies in an area of its own, with a directory of records.
Record zero-three holds the serial number.
Record one-six holds the Windows key.

## Scene 9

And the last manufacturer, Apple. The Apple D-M-I button.
The data lies in the Sys-F store inside N-V-RAM.
The program adds a note: the serial number does not begin the way the board's serial number does.
On a Mac as it left the factory, both begin with the factory's code.
Here the serial number begins with D-G-K.
The board's begins with C-zero-two. So the serial number was changed, or it came from another machine.

## Closing card

Byte Ripper.
The board's data in dumps from Lenovo, ASUS, Acer, HP, Huawei, Panasonic and Apple. For Windows, macOS and the browser.
