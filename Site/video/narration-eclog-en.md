# The film on the EC event log: the voice-over

Made from `narration-eclog.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.


## Scene 0

A laptop board has an E-C controller. It manages the power and keeps an event log of its own.
This dump is read from the controller itself. Its size is one hundred ninety-two kilobytes.
We open the Tools menu, UEFI Structure.
In the tree we open the E-C firmware, then its run-time data, and select the event log.
In the dump the log takes only one hundred twenty-eight bytes.
The program shows it as a readable list of events.

## Scene 1

This board is from a Lenovo Legion five. The log has thirty-two records: the event code, its meaning and the temperature.
Code twenty: the graphics processor stopped answering the controller over the S-M bus.
The button in the row opens an explanation. The controller resets itself, and its pins return to their reset state.
Most voltage regulators turn off, and the board switches off.
The graphics processor no longer gave a reading, and the main processor was at seventy-nine degrees.
The next record: the controller starts after the reset.
Further down, the same failure is recorded again.
The log tells you where to look for the fault: the graphics processor and its S-M bus line.

## Scene 2

Now a dump of the controller from another board, from a Lenovo Legion five Pro.
Here the code is sixty-six: at power-on the platform stayed in reset.
It happened nine times, and each time the controller switched the board off.
The last three records are normal shutdowns.

## Scene 3

To see the log, you need a dump of the controller itself. For comparison, we open a BIOS dump of the first board.
It holds a copy of the E-C firmware.
The copy has no run-time data, only the firmware itself.
The log area is empty: the log is kept only in the memory of the controller on the board.

## Scene 4

The program identifies the board by the firmware of its controller.
The meaning of each code was found by analysing the firmware itself.
The codes differ between boards, so the firmware of each board has to be analysed separately.
For now the program knows the codes of several Lenovo Legion boards. Others will be added over time.

## Closing card

Byte Ripper.
It shows the E-C event log: what the controller recorded before the board switched off. For Windows, macOS and the browser.
