# The film on working through a dump with AI: the voice-over

Made from `narration-agent.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.


## Scene 0

An Acer Nitro five board does not start. We will work through its dump together with an A-I agent.
On the left is the dump from this board. The BIOS version is one seventeen.
On the right is the manufacturer's clean BIOS, version one twenty, without any board data.

## Scene 1

An A-I agent can be connected to the program through M-C-P.
The settings have a section of their own for this, called Agent. Here you allow agents to connect.
Below, you choose the agent's program and copy the ready-made command that connects it.
The Agent button opens the request log.
On the left is the agent's program. In this film it is Claude Code.
On the right are its requests to Byte Ripper.

## Scene 2

We write the task in plain words: the board won't start, what is wrong with the dump?
A clean BIOS is open next to it. What can be fixed?

## Scene 3

The agent reads both dumps through Byte Ripper. This is a recording of a real session, only the waiting is shortened.
The log shows each request: the tool, the arguments and the answer.
The agent checks the UEFI structure, the M-E region, the variables, the board data and the FIT table.
As it works, the agent writes what it has found.

## Scene 4

Here is its answer. A block of sixty-four kilobytes is erased in the main part of the BIOS.
Let us look at this address in the dumps. On the left the block is filled with F-F bytes, and on the right, in the clean file, there is data.
The erased block is inside the compressed D-X-E volume. The volume can no longer be decompressed, so the board stops early in the boot.

## Scene 5

The rest is fine. The M-E version is the same, and only its data area differs.
The serial numbers, the board's identifier and the variables are in place.

## Scene 6

The BIOS versions differ, so together with the erased block, every area that depends on the version has to be copied.
The agent found five such areas.
The board's own data stays as it was.
Before flashing, it advises reading the chip again: it may have been just a read error.
And it asks whether to copy these five areas.

## Scene 7

We agree.
The agent copies the areas and checks the result itself.
The log shows five copy requests, one for each area.
Among them is the D-X-E volume, which held the erased block.

## Scene 8

Let us compare the board's dump before the repair and after it. Before, the block is filled with F-F bytes.
After the repair the data is in place. The new bytes are marked in red.
The board's serial numbers and identifier are unchanged.

## Scene 9

The agent sums up. The D-X-E volume can be decompressed again.
The BIOS version is now one twenty.
The dump differs from the clean BIOS only in the data of its own board.
You save the file yourself. The agent advises a new name, so that the original dump stays intact.
Whether the board starts will be clear after flashing.

## Closing card

Byte Ripper.
It gives an agent access to the dump: the agent looks for damage and proposes a repair, and the decision stays with you. Work with an agent is available on Windows and macOS.
