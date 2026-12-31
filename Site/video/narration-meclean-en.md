# The film "Clean the ME region and unlock the descriptor": the voice-over

## Why clean the ME region

A used board's M E region holds data bound to its chipset. Once the chipset is replaced, that data is no longer valid.
With the M E region of another chipset, a board may be slow to power on, reset on a timer, or not power on at all.
Let's open a dump of an Acer laptop in M E Analyzer. The state is Initialized: the M E has already run on this board and written its own data.
The E O M line is a warning: the first boot will end Manufacturing Mode. On a new chipset this cannot be undone.
The second part of this film shows how to keep Manufacturing Mode open, so the chipset's fuses are not burned for one particular board.

## Clear ME

The M E region holds two sets of data. The first is the working data, called M F S. It is created by the M E itself, which runs inside the chipset.
The second is the manufacturer's O E M configuration. It is set when the image is built.
Click Clear M E. The program will remove the working data and return the region to the manufacturer's configuration.
The dialog lists the areas to be cleaned, and the warnings. Read them before you write the chip.
Confirm. The state is now Configured: the manufacturer's configuration is in place, and the old chipset's data is gone.
On the first boot the M E will create its working data again.

## Checking the result

Let's check the result on another board. We have two dumps of it: before its first boot and after.
Clean the second dump and compare it with the first.
The M E region matches completely, byte for byte. This is the state the manufacturer programmed it in.

## When the OEM settings are gone

On a used board with C S M E 11 to 14, the original manufacturer's configuration may be gone. The M E needs only its working data, and in time it may delete the original O E M configuration.
The program will try to restore the manufacturer's configuration from the working data.
Encrypted settings, such as the H D C P port, cannot be read that way. Take them from the manufacturer's bios or from a dump of an identical board.
The region can also be cleaned without a file. The encrypted settings then take Intel's defaults.

## Unlock FD

Back to the Acer dump. Click Unlock F D.
The program will open access to every region in the flash descriptor and turn the E O M setting off.
The E O M line now shows that the first boot will leave Manufacturing Mode open.

## Before writing the chip

Each operation can be undone in one step.
Always keep the original dump. After the repair, restore the descriptor's factory access rights from it.
Cleaning does not change the chipset's fuses. Firmware T P M keys are lost, and BitLocker will ask for the recovery key.

## Closing

ByteRipper.
Cleans the M E region and unlocks the flash descriptor in dumps with C S M E 11 to 16, 18 and 19. For Windows, mac O S and the browser.
