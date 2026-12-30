# EC run-time data

What an embedded controller writes into its own flash while it runs, as the
reviews of the Lenovo Legion (ITE) and Dell Alienware m17 R3 (ENE) EC firmwares
established it, and as `Packages/ECRuntimeData` reads it from a dump of the controller's chip.

The parser is the executable form of this document. Where the two disagree,
the code and its tests are right and this page is out of date.

## Scope

| Board | Firmware | Controller | Module SHA-256 | Review |
|---|---|---|---|---|
| Lenovo Legion NM-D562, NM-D563 | `ITE8380-EC-V0.00` | IT8227E | `889159a794a3015e5547312b224db1f43c76daeddb90069ee856e32b6eac2b39` | 889159a7 |
| Lenovo Legion 5 Pro 16ITH6H, NM-D711, build in its BIOS images | `ITE8380-EC-V0.00` | IT8380 (per the string) | `d90396971052e6980b3e0baad9e2473fe1ad323e8e95feb4069380d4636f4a5c` | d9039697 |
| NM-D711, second build (in no BIOS image) | `ITE8380-EC-V0.00` | — | `4cd959a439cda27b076e895a83e2ba91df960889832c578f2dc1d358bf1eef37` | same log code as d9039697 |

NM-D562 and NM-D563 run one firmware. The module hash is taken over the
image's program with byte 0x8D masked (`ECImage`), so a BIOS copy and a chip
read of one build share it.

The chip reads the layout was checked on:

- NM-D562: two reads, `…CRC32_0x48A9B982` (three boot retries) and
  `…CRC32_0x4EB38A0A` (a full log).
- NM-D563: `…CRC32_0xD5498830`.
- NM-D711: two reads, `ITE_I2C_822702_192KB.orig.bin` and `….BAD.orig.bin`.

The tests read them from the folder named by `EC_CHIP_READS`.

## Where the data is

A chip read is 0x30000 bytes (192 KiB). Addresses are offsets in the read,
which are also the EC's flash addresses.

The run-time data starts at 0x2A000 (`ECChipFamily.iteNDS32.runtimeAreaStart`).
Every area lives in a 1 KiB erase sector of its own, and an erased sector reads
`FF`. A BIOS copy of the image holds this range erased, so nothing is read from
it. A BIOS update that writes the EC firmware erases it too.

| Address | Size | NM-D562 / NM-D563 | NM-D711 |
|---|---|---|---|
| 0x2A600 | 1 | Boot retry counter | not used |
| 0x2A800 | 1 | Host flags | Host flags |
| 0x2B800 | 32 × 4 | Event log, 32 records | — |
| 0x2B800 | 28 × 4 + 4 | — | Event log, 28 records and an overflow slot at 0x2B870 |
| 0x2B87F | 1 | — | Boot watchdog flags |
| 0x2BC00 | 1 | Auto power-on | Auto power-on |

A byte inside the image also counts as run-time state: **0x8D**, byte 13 of
the signature at +0x80. It is 0xAF as distributed. The EC clears it to 0x00 the
first time it starts from that flash (`EflashClearSignatureByte`, 0x11F08 in
NM-D562). This byte is masked out of the module hash.

Written bytes outside every known area are reported as **unknown data**, one
stretch per 1 KiB sector, from 0x2A000 to the end of the chip.

## The values

### Boot retry counter, 0x2A600 (NM-D562 only)

How many times in a row the EC reset itself because the BIOS did not confirm a
power-on within about 21 seconds of entering S0. The BIOS confirms with host
command 0x8E.

- `FF` (erased) reads as 0. Values 0–3 are counts.
- Any other value is one the firmware never writes, and is shown raw.
- The EC clears the counter shortly after the BIOS confirms.
- A non-zero count means the last power-ons did not reach the BIOS driver that
  sends the confirmation.

### Host flags, 0x2A800

- **Bit 1** is a one-shot permission for a change of BIOS settings made from
  the operating system. The BIOS takes it before it applies such a change.
  - The host sets it with command 0x59/0xA3 on NM-D562, and with the message
    `01 51 'ZCL'` on NM-D711.
  - The BIOS takes it with command 0x7F. On NM-D711 that command is probable,
    not established.
- The EC keeps the byte across resets and does not act on it itself.
- An erased byte reads as set. The other bits are unused.

### Boot watchdog flags, 0x2B87F (NM-D711 only)

`FF` (erased) reads as 0.

- **Bit 0:** the host armed the boot watchdog. While it is set, every power-on
  starts a count of about 45 seconds, which the host stops once the BIOS is
  running.
- **Bit 1:** the count ran on for about 40 seconds without being stopped, and
  Top Swap was requested. Only the host clears this bit.
- **Both bits set:** the EC drives `TOP_SWAP_EN` high at every power-on, so the
  chipset boots from the backup boot block.
- **Count runs out:** the EC logs event 0xAA, resets itself and powers the
  machine on again.

The bits and what they do are established. Reading the mechanism as a BIOS
boot watchdog with Top Swap recovery is an inference.

### Auto power-on, 0x2BC00

Bit 7 clear arms one automatic power-on: the next time the EC goes from G3 to
S5 with the adapter in, it powers the machine on by itself and then erases the
byte. It is probably used to finish an update after a power loss.

## The event log, 0x2B800

A record is 4 bytes:

| Byte | Meaning |
|---|---|
| 0 | The record's own offset in the log: 4 × slot (`00`, `04`, …). `FF` = the slot is free |
| 1 | Event code (per board, see below) |
| 2 | Processor temperature, whole °C; 0 = no reading |
| 3 | GPU temperature, whole °C; 0 = no reading |

The log is in time order from slot 0. Records fill slots one after another,
and none follows a free slot.

The parser refuses the whole read, rather than show values off another layout,
in any of these cases:
- a used slot's byte 0 does not match its slot;
- a record follows a free slot;
- every area is erased.

**NM-D562.** 32 records. When the log is full and the last record's GPU byte is
`FF`, the firmware takes the log as not full and loses every later record. The
detail says so.

**NM-D711.** 28 records, then an overflow slot at 0x2B870 whose byte 0 is
0x70. Once the log is full, a new record goes to the overflow slot and
overwrites the one before it. NM-D711 logs a normal shutdown (0x01) after
every 0x66 for the same power-off, so the pair is shown as one event.

### Event codes, NM-D562 / NM-D563

Source: the `EC_EVENT_CODE` enum of review 889159a7. Codes marked *inferred*
are the review's reading, not read off the code.

| Code | Event | What the EC does |
|---|---|---|
| 0x01 | Normal shutdown to S5 | — |
| 0x03 | Processor thermal trip: `CPU_THERMTRIP` low in S0 | Pulses RSMRST and shuts down |
| 0x04 | The host asked for power state S5 | — |
| 0x08 | Power-state timer ran out outside S5 and G3 | To S5 |
| 0x0A | Battery above 64 °C in S0 | Pulses RSMRST and shuts down |
| 0x0B | A board temperature sensor (0x4C or 0x4D) stopped answering in S0 | Resets itself |
| 0x0E | The battery stopped answering in S0 or S3 while not charging | Pulses RSMRST and shuts down |
| 0x11 | Processor ≥ 115 °C for 3 polls | Watchdog reset |
| 0x12 | GPU ≥ 98 °C for 3 polls | Watchdog reset |
| 0x20 | The GPU stopped answering temperature reads in S0 | Resets itself |
| 0x22 | Processor temperature sensor (0x4C) stopped answering | Resets itself |
| 0x33 | Board near the processor (diode QS16) ≥ 112 °C for 3 polls | Watchdog reset |
| 0x34 | Board near the GPU (diode QS15) ≥ 97 °C for 3 polls | Watchdog reset |
| 0x3A | The RSMRST delay the host requested ran out in S0 | Pulses RSMRST and shuts down |
| 0x40 | Battery at 2 % on battery power for 50 polls | Pulses RSMRST and shuts down |
| 0xA6 | Battery fault, step 1 | Masks its interrupts |
| 0xA7 | Battery fault, step 2 | — |
| 0xA8 | Battery command 0x8C failed 6 times, or battery fault handling stopped below 95 % | — |
| 0xA9 | The second battery query failed 6 times | — |
| 0xAA | Platform reset requested by the host while still in S0 | Pulses RSMRST, then powers on from S5 |
| 0xEC | EC start after a reset of its core only (*inferred*) | — |
| 0xFC | EC start after power reached the EC, or the second record of one start (*inferred*) | — |
| 0xFD | EC start after an unidentified hardware reset | — |
| 0xFE | EC start after a watchdog reset (*inferred*) | — |
| 0xFF | EC start after a watchdog reset, the EC's own resets included (*inferred*) | — |

### Event codes, NM-D711

Source: review d9039697. A code is a board's own: 0xAA is a platform reset on
NM-D562 and the boot watchdog on NM-D711.

| Code | Event | What the EC does |
|---|---|---|
| 0x01 | Normal shutdown to S5; temperatures always 0 | — |
| 0x04 | The host asked for power-off | To S5 |
| 0x08 | Power-state timer ran out outside S5 and G3 | To S5, on again ~3 s later |
| 0x0A | Battery ≥ 65 °C in S0 | Watchdog reset |
| 0x0B | Sensor at SMBus 0x4D failed 69 reads in a row in S0 | Watchdog reset |
| 0x0E | Battery did not answer for 150 polls on battery, in S0 or S3 | Watchdog reset |
| 0x11 | Processor ≥ 100 °C on 4 checks in a row | Watchdog reset |
| 0x12 | GPU ≥ 98 °C on 4 checks in a row | Watchdog reset |
| 0x20 | The GPU stopped answering temperature reads in S0 | Watchdog reset |
| 0x33 | Board sensor remote 2 (0x4D, register 0x23) ≥ 99 °C on 4 checks | Watchdog reset |
| 0x34 | Board sensor remote 1 (0x4D, register 0x01) ≥ 97 °C on 4 checks | Watchdog reset |
| 0x3A | The power-off countdown the host set ran out in S0 | Holds `PBTN_OUT_N` low ~5 s |
| 0x40 | Battery level below 3 on battery in S0 for 50 polls | Holds `PBTN_OUT_N` low ~5 s |
| 0x66 | Platform stayed in reset: `EC_PLT_RST_N` still low after `EC_SYS_PWROK` at power-on | To S5 |
| 0xA6 | Battery fault, step 1 | Masks its interrupts |
| 0xA7 | Battery fault, step 2 | — |
| 0xA8 | Battery command failed 6 times, or battery fault handling stopped below 95 % | — |
| 0xA9 | The second battery query failed 6 times | — |
| 0xAA | Boot watchdog ran out: no host acknowledgement in ~45 s | Watchdog reset, on again with Top Swap |

## Which board a read belongs to

1. **A known build.** The module SHA-256 is one of the three above. Its board
   and its event codes are established.
2. **An unknown build that holds NM-D711's log routine.** The image's code
   below 0x2A000 contains NM-D711's event-log push, a 35-byte sequence
   (`ECRuntimeData.nmD711LogPush`). The sequence shifts the 4-byte code history
   at RAM 0x80367–0x8036A and calls the append routine. It occurs once in each
   NM-D711 build and never in NM-D562's.
   - Such a build is read in NM-D711's format. The board is shown as an unknown
     build, and the meanings of its codes as probable.
   - The read is refused if NM-D711 could not have written the log:
     - it holds a code NM-D711 never logs (0x03, 0x22, 0xEC, 0xFC–0xFF);
     - or any byte between the overflow slot and the watchdog flags is not
       `FF`.
   - A build that moved those RAM addresses is not found, and is not read.
3. **Anything else** is not read: another firmware may keep other data at
   these addresses.

## ENE KB9542, project FDQ51 (`ENESettings`)

Board LA-J521P, Dell Alienware m17 R3. Source: the `eflash_area` record of review
5d4dd31c. Two builds are known, by module SHA-256:

| Module | Read |
|---|---|
| `5d4dd31c125f046d4b2f5dbc0fa0cee2a10160a3be47ff53b38541eaa79b5c16` | the reviewed one, `EC_ENE.bin`, its data area erased |
| `1f75a2510de1ea1b8d6e30bd670d85e3ab68749289988783e8263f695009f5a2` | three reads of boards; the nine functions the format rests on, and what they call, are the same instruction by instruction but for moved addresses |

A read is taken for this layout when the image is an ENE 8051 one of the
project `FDQ51`, its own code gives 0x27000 as the start of the records, and it
ends at 0x28000. Another build of the project is read with its meanings as
probable. Another project is not read: a KB9540 of the Dell LA-K453P (`GDP53`)
keeps a ring of the same form there, which no review has explained.

| Address | Size | Holds |
|---|---|---|
| 0x27000 | 16 × 0x80 | Settings records |
| 0x27800 | 8 × 0x100 | The computer's own data, device identifiers among them: never decoded |

A review gives these addresses as the code sees them, in the window
0x0000–0x3FFF: 0x27000 is 0x3000.

A slot is valid when it opens with `5A A5`. The EC writes a new record to the
next slot, 15 being followed by 0, then clears the slot of the one before, so one
slot is valid. With none, or more than one, it starts with its defaults, and
clears all 16 before it writes again. Its clearing leaves `00`. `FF` is an area
erased from outside, or an image as distributed: the two cannot be told apart.

| Byte | Holds |
|---|---|
| 0x00 | `5A A5` |
| 0x04 | Last power-on: 0 none stored, the default, 1 power button, 2 restart countdown, 7 chipset request (*inferred*), 8 and 9 adapter (*inferred*), 0x0A lid opened. Not written while the latch is set |
| 0x05 | Last forced shutdown, stored only while the laptop is on. Bit 7: the restart countdown was running. 0 none stored, the default (0x17BE9), 1 the chipset ended the running state (SLP_S4#, *inferred*), 0x17 the same with SLP_S4# still high (*inferred*), 2 processor temperature (*inferred*, no code that stores it was found), 0x0A battery at 70 °C or more (0x2034E), 0x0C battery voltage low, 0x1B rail protection (OV_UV_P1), 0x1C battery protection of unknown cause; 5, 8, 0x10, 0x1E and 0x1F are not decoded |
| 0x06 | A byte of EC RAM, stored with the reasons 2, 0x0A and 0x0C only, and not when bit 7 is set (0x12C98 compares the whole byte); otherwise left from an earlier shutdown |
| 0x08 | Reset cause, values not decoded |
| 0x0F, 0x13, 0x19 | Settings, not decoded; 0x13 is a counter |
| 0x1A | Input latch: 1 set, 0 not set |
| 0x1E–0x7F | Not written |

Latch 1 with reason 0x1B: the last forced shutdown stored was a trip of the rail
protection while the laptop was on, and the latch is set. They need not be of
one trip: clearing the latch (0x693A) leaves the reason, and a trip with the
laptop off sets the latch and stores no reason (0x22690, 0x12C98). Which rail is
not in the record.

## Where the facts come from

- **The reviews on the analysis server.** Review 889159a7 holds the layout as
  its `eflash_area` record, and its `EC_EVENT_CODE` enum. Review d9039697 holds
  NM-D711's. Read them with `ghidra_records` and `ghidra_type_definition`.
- **EC Manager's notes**, `byteripper-EC-analysis/results/`:
  - `EFLASH-meaning-fixes.md`: the meanings written into NM-D562's module.
  - `D711-build-diff.md`: the two NM-D711 builds and their area at 0x2B800.
- **The code**:
  - `Packages/ECRuntimeData`: `ECRuntimeData` for the layout and the rules,
    `ECEventTable` for the codes, `ECRuntimeReport` for the words the app shows.
  - `ECImage/ECParts` for where the run-time data starts.
  - This code is the same in `main` and in `ghidra-uefi-skill`.
- **The help**: the run-time data section of the UEFI Structure page in `main`,
  and of Code Analyses on the branch.

## Adding a board

1. Review the firmware's code that writes its flash data area, and record it as
   the module's `eflash_area` record.
2. Check the layout on at least one chip read of that board.
3. Add the build's SHA-256 to `ECRuntimeData.builds` and its codes to
   `ECEventTable`. Add the board's areas when they differ.
4. Add a test over the read, under `EC_CHIP_READS`.
5. Update this page and the help in all three languages.
6. The parser must not depend on the analysis server, so the change can be
   taken to `main` unchanged.
