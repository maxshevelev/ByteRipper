---
name: ghidra-ec
description: Review an embedded-controller (EC) firmware image in Ghidra through ByteRipper's `ghidra_` tools — an ITE IT83xx/IT8227E image on the Andes NDS32 core or an IT85xx/IT557x image on an 8051 core, and ENE 8051 images (904x, 905x, 9800 series; §3b), opened as a module of kind EC — into C that reads like source, with register names, interrupt handlers, the host interface and a module description published into the code store. Use when a person asks what an EC firmware does, which register or pin a function drives, what an EC RAM offset or host command means, or why a laptop's EC misbehaves (power, battery, fan, keyboard). Read together with ghidra-review, the common rules.
---

# An EC firmware image in Ghidra

A rule marked **TBD** is settled by the first review that meets it.

An EC image is a bare microcontroller program: no PE header, no GUIDs, no
protocols, no EDK2. What it exposes and listens to are hardware registers,
interrupts and the host interface. Those take the place of UEFI interfaces.

**Read the common rules first**: `ghidra-review` (`SKILL.md` and
`reference/description.md`), what every review follows. This file holds what is
different or added for an EC. Where they disagree, this file wins:

- a peripheral register is named by its label from the register map (E8),
  never by an equate as N9 says; the EC's RAM (0x80000 and up on most NDS32 images,
  DATA/IDATA and XDATA on an 8051) is the module's own data, not an address
  outside the image;
- groups follow rule 9 below, not what rule 3, V16 and X9 say of shared things.

An EC review has no use for the `ghidra-uefi` rules: GUIDs, PPIs, protocols,
depex, PCDs, POST codes and x86 are not here.

| reference | what it holds |
|---|---|
| `reference/it83xx-registers.tsv` | the register map ApplyItEc labels from: address, block, name, width |
| `reference/it83xx-irqs.tsv` | INTC interrupt number → source |

## 1. The image and its identity

- **E1.** The module is the linked image, not the region it sits in. Its extent is the end of the crt0 `.data` initializer. The SHA-256 is taken over [0, extent) with the bytes the EC rewrites set to 0 (on IT8xxx, byte +0x8D). A BIOS copy and a chip read of the same firmware are one module.
  Why: the UEFI region is padded, and a chip read carries runtime data past the extent plus a rewritten signature byte. On IT8227E the code at 0x11F08 clears +0x8D when it is non-zero.
- **E2.** The bytes past the extent are the EC's flash data area, not the module. ApplyItEc labels each address it can show the code uses as `FlashRef_xxxxx`. Describe that area only from the code that reads or writes it, never from one dump's values.
  - ApplyItEc labels a value past the extent only when the code uses it as a flash address: dereferenced, passed to a routine that writes the SMFI ECINDAR registers (or its wrapper), or passed as separate bytes to one (`f(2, 0xA6, 0)` = 0x2A600). Only an instruction the program holds counts: `ghidra_ec_reapply` lists what comes from data or undecoded bytes as `references_undecoded`; when such a place is code, decode it and call it again. An address moved through a register copy before the call gets no reference; add it by hand.
  - The flash data area past the extent — to host_update_size, on a chip read to the end of the read, and past either as far as the code is shown to use the flash (TOOL_CONTRACTS §18 W7) — is the `eflash_data` block, with no bytes: a label there takes a type and a plate. Type it with its record format.
  Why: it differs between reads of the same chip, and a BIOS update rewrites it.
  A `FlashRef_` gets a name for its meaning only once the code proves it. That name starts with `Eflash` and keeps the address: `EflashLog_2B800`.
- **E2a.** A function's body holds the cases of its switches (TOOL_CONTRACTS §18 W8). After `ghidra_ec_reapply`, `ghidra_function_create`, `ghidra_redecode` or `ghidra_code_mode`, read `switches`: every function listed there as `reviewed` is read again whole, and its plate, comments, names and records corrected, before the next publish. `switches_not_recovered` names each jump still without some of its cases and why; say so in that function's plate. A jump with a flow override is left alone until `ghidra_flow_override` takes the override off.
- **E2b.** A $gp-relative access refers to the address it reaches (TOOL_CONTRACTS §18 W9). Where `ghidra_ec_reapply` answers with `gp_references`, those references stood at the bare displacement (`was`) and now stand at `address`. Before the next publish, read again each function marked `reviewed`, the name and comment at `was` where the row has `was_name`, the texts of the datum at `address`, and its EC RAM row: a "never written" or a list of readers there was made without these accesses. `gp_references_kept` names each reference left where it was and why; check those by hand. A row with `added` is a reference that was missing; a row with `through` is reached by a pointer made with `addi.gp`. In a loop (`loop: true`, and every such access in `gp_loops`) only the first round has a reference, unless the analysis made more: work out the other addresses from the instructions.
  Why: the texts were written without the added cases, and the review level stays `full`, so nothing else shows that they are out of date.
- **E3.** A Ghidra address is an offset in the image (flash starts at 0). The SPI address is the node start plus that offset. In a chip read, offset and address are the same. Say which one you mean.
- **E1a.** Before an EC module's first publish its board is known (CATALOG C2): from its dump's description in the console where there is one, otherwise named by the reviewer with `code_catalog_link`, with the evidence C2 lists and its quote. The board is required; the model may stay empty. The publish makes the link (C3). A chip read names neither model nor board: the ITE kit string and the Compal project code are no evidence, so take the person's word or note. A BIOS copy's DMI names the model, seldom the board; the board needs its own evidence. A sibling module or a file's name is never evidence (as rule 2a keeps a board). Where nothing names the board, nothing is linked and the person is asked; a subagent does not ask: it says in its report what it found and what is missing, and the session that briefed it asks. An EC image cut from a BIOS dump takes that dump's board where the dump is described, the profile `ec` and no version; what it names describes no dump: it goes to the EC module's source only. The same EC module is one firmware whichever dump made it (CATALOG C5). When the answer carries `identify`, another EC build of the board is already there: ask the person for what tells them apart, usually the version (a date of the read, the BIOS version it came with, or a label of theirs), or the model when the two come from two models, and name it with `code_catalog_link`. The common steps, the order of evidence and the `word` to give are ghidra-review G15. Why: the catalogue shows which boards' EC is reviewed only from links made on evidence, and two builds of one board (NM-D711) are two firmware.
- The host updates the EC by rewriting `host_update_size` bytes (module metadata; 0x2C000 on IT8227E). That size is not the extent.

Open the module with `ghidra_create {document, node}` on the EC image node. The answer gives its kind `EC`, family `ite-nds32` and language `NDS32:LE:32:default`.

## 2. What ApplyItEc lays out before a review

| range | block |
|---|---|
| 0x000000–extent | `flash`: vectors 0x00–0x67, `Signature` 0x80, `VersionString` 0x90, code, rodata, `DataInitSource` |
| 0x080000–0x083000 | `ram`: .data (`DataInitTarget`), .bss, the stack (SP starts at 0x83000). An image whose reset code puts its RAM elsewhere has the block there (0x100000–0x10F800 in the ITE5508 boot image seen; 0x80000–0x90000 in ITE5508-COMPAL01, with the stack at 0x8F800, below the RAM's end): `ram` in the answer of `ghidra_create`, also by `module`. Compare the block with the addresses the code uses before you review, above all with the warning `ec_ram_assumed` or `ec_ram_uncertain`; an access just outside it is reported, not taken for a register |
| 0xF00000–0xF10000 | `regs`: the EC registers, labelled from the map, volatile |

Named in advance:
- `ResetEntry`, `main`, `Exc_<name>` for the exception vectors.
- `Isr_Lvl<N>` for vector stubs 9–25 (N = level 0..16), plus `IsrCommonEntry`, `IsrLevelTable` and `IsrLevelHandler<N>`.
- `IsrDispatch`, which reads IVCT 0xF01110 and calls `IsrIrqTable[irq]`. Each table entry gets one `Isr_Irq<NNN>`, with the source in its plate when the IRQ map names exactly one. A handler shared by several IRQs is `Isr_IrqShared_<lowest>`, and its plate lists them.
- `PinDescTable_A` and `PinDescTable_B`, without a type.

The code that keeps running while the host reflashes the EC is mapped from flash into scratch SRAM by hardware (the SMFI SCAR registers). There is no software copy, and that code lies inside the extent.

- **E4.** A global's initial value is in `DataInitSource` at (address − `DataInitTarget`). Everything in `ram` past the initialized data starts at 0; that is where K2 reads.
  Why: `ram` has no bytes in the image, so Ghidra shows `??`.

## 3. NDS32 as the decompiler sees it

- Instructions are 16 and 32 bits long and stored big-endian. Data is little-endian.
- Arguments go in $r0–$r5 and the result in $r0 ($r0:$r1 for 64 bits). $r6 and up are callee-saved through `push25`/`smw`. $gp is $r29, $lp $r30, $sp $r31. **TBD**: whether the core uses the reduced register set (push25 in this build saves only s0–s2).
- A function starts with `calling_convention: unknown`. `ghidra_signature` sets it to `default` and renames the function from the signature, so no separate `ghidra_rename` is needed.
- A 1-byte enum is written `typedef enum TAG : unsigned char { … } NAME;`. Without `: unsigned char` it is 4 bytes and breaks every byte-wide carrier.
- **E5.** A 32-bit constant is built from `sethi` + `ori`/`addi`, sometimes in a chain of three. Give `ghidra_equate` the whole value the C prints, at the last instruction of the chain. After a `slt`/`slti` bound that is the bound plus one (0x1B7741 for `< 0x1B7741`). The name lands on the C's folded constant (`in_c_only: true`). Read `in_c` in the answer. If it is refused, explain the constant in a `pre` comment at the `sethi` (N3, N5). A `movi` constant that carries meaning, such as a GPCR mode or an SMBus HOCTL value, takes an equate too. A negative `movi` followed by a byte store (`movi -0x80` + `sbi`) goes into the enum at its byte value (0x80) and the name shows at the store. ITE pin control (GPCRxn): bit 7 = input, bit 6 = output, 0x00 = alternate function (pull-up/down in bits 2 and 1); so 0x80 makes a pin an input and 0x40 an output. Check it against the code before writing a direction: an output is followed by data writes to the pin.
  Why: no single operand holds the whole value. A `sethi`/`ori` pair that builds a register address or a named RAM datum already prints by its label and needs no equate. E5 is for values.
- **E5a.** Once the first byte of `ram` (0x80000) is named as a byte array, a constant 0x80000+n can print as `Name + n` even when it is no part of that datum. UINT8 is a char type, and the decompiler lets a constant point into a char array. Read such an expression at the instructions. Where it is a value, not an access, equate it (E5) or comment it.
  Why: the DLMB value 0x80001 printed as `TaskEventPending + 1`.
- **E6.** A global reached through $gp (`lwi.gp`, `swi.gp`, `addi.gp`) is a datum at $gp + displacement. $gp is set once, in the reset code (0x80000 on the IT8227E builds). Name and type the datum. Most RAM accesses of those builds use absolute `sethi` + `ori`/`addi`, but some go through $gp: count both when you list a datum's readers and writers.
- **E7.** A `jral` or `jr` through a register is an indirect call. Trace the register to its `sethi`/`ori` or its table load, type the table, and name the target of every slot (K4, K7). A target inside a datum ApplyItEc defined (a string that runs too long) is code: report it, and decode it from `read` with the encoding checked against this image's own prologues (`push25` = FC 0x, `pop25` = FC 8x).
- **E7a.** A register the reset path reads but never writes (for example `ta` at ResetEntry) has an unknown value. Search the image for code that builds the entry address (`find_bytes`) before naming the branch it chooses. Without such code, write "unproven" in the plate.
  Why: the vector at 0 is a plain `j`, so nothing in the image says what such a register holds at reset.

## 3a. An 8051 image (family ite-8051: IT85xx, IT557x)

ITE's older ECs run an 8051 core. Their images are Keil C51 builds: `LJMP` at 0, the signature at 0x40, `ApplyIte8051` instead of `ApplyItEc`.

- **Addresses are offsets in the image.** CODE 0x0000–0x7FFF is common. The window 0x8000–0xFFFF shows one 32 KB bank, and bank n is the image's bytes from 0x8000·(n+1). Every tool takes and gives a banked address as its offset in the image: bank 2's 0x8AE0 is 0x18AE0, the same number `find_bytes` and the dump show. Ghidra's own names carry the bank and the window address (`FUN_BANK2__8ae0`).
- **Other spaces have their own range.** XDATA is at 0xF00000, so the EC registers keep the IT83xx map's addresses (KBC 0xF01300, PMC 0xF01500, GPIO 0xF01600, SMBus 0xF01C00, INTC 0xF01100). IDATA is at 0xE00000, SFR at 0xE10000, bit addresses at 0xE20000. The registers carry the IT83xx names, marked as not verified for the 8051 part: check a name against what the code does with the register.
- **A call across banks is a call.** The common area holds the far-call table: each entry is `MOV DPTR,#target; LJMP ?B_SWITCH<n>`. The import makes every entry a thunk of its target in bank n, so a caller's C reads `Target();`. Name the target, never the thunk: the thunk prints the target's name. A row that lost its thunk (in either 8051 family) is restored with `ghidra_function_create` at the row: read `thunk_of`, or `row_left_plain` for why it stays a plain function. `?B_SWITCH<n>` selects bank n (P1.0/P1.1) and jumps to DPTR. The target's `RET` goes through `?B_RESTORE<n>` of the caller's bank. `?B_CURRENTBANK` keeps the caller's bank.
- **A switch is a switch.** Keil compiles a sparse `switch` to `LCALL ?C?CCASE` (a byte in A) or `LCALL ?C?ICASE` (a word in B:A), followed by a table of {target, value} pairs and a default. After the analysis the pass marks each table as `CaseTable_<call>`, decodes every target, and reads the call as a switch in its function's C. Ghidra cannot recover the values from such a table, so it prints every case label as `0xbad1abe1bad1abe1`. Each target's `pre` comment gives its values (`case 0x45 (?C?CCASE at 0xE028)`), and the table holds them. Read the values from those comments, never from the labels. A project made before this pass gets it from `ghidra_ec_reapply`.
- **An operand after a call is data.** `?C?LSTKXDATA` (and any Keil helper that reads bytes through its return address) takes a constant inline after its `LCALL`: the pass makes those bytes a byte array with the value in an end-of-line comment and lets the caller's flow go on after them. A caller the analysis split there is one function again; a second half a review had already named stays and `ghidra_ec_reapply` lists it in `keil_inline_split_kept`, to join with `ghidra_function_merge`.
- **Interrupts are the 8051's vectors**: ResetEntry at 0, then Isr_Int0, Isr_Timer0, Isr_Int1, Isr_Timer1, Isr_Serial and Isr_Timer2. How ITE's INTC drives them is read from the handlers, not assumed. The `irq_map` record names what a handler serves.
- **C51's conventions**: arguments in R7, R5, R3 (bytes) or R6:R7, R4:R5, R2:R3 (words), a generic pointer in R1–R3; the result in R7 or R6:R7. `ghidra_signature` places them so by itself; where Keil passes a parameter in memory (a fourth parameter, its registers already taken, a size with no registers) it refuses with `storage_needed` and names the parameter: find in the function's code where it reads that parameter, then give `storage` for every parameter, an XDATA place as `0xF00787:1`. Do not guess the place: if the code does not show it, leave the signature as it is and say so in the plate. A function signed before 2026-12-16 whose answer carried `keil_c51_storage` keeps wrong places until it is signed again with `storage`. Bit fields are allocated from bit 0: declare a register's bits from the least significant up (PSW: `P`, `F1`, `OV`, `RS`, `F0`, `AC`, `CY`), and `ghidra_type` lays them out so; a bit-field type defined before 2026-12-08 read from the top and is defined again with the same C. C copied from the screen before 2026-12-16 printed bit fields from the top: check `bit_offset` of a type defined from it against the register. `int` is 16 bits. Locals and globals live in DATA/IDATA (0xE000xx) or XDATA. A pointer can be generic (3 bytes: space tag and address) or name its memory: `BYTE xdata *Index`, also `idata`, `data`, `code`, in a signature, for a variable, in `ghidra_type` and in `ghidra_set_data`. Without the word it points into code memory, and the answer says so in `points_into`. `pdata` is refused. Read in the code which space the pointer goes to (MOVX, MOVC, MOV @Ri, or the tag of a generic one) before typing it.
- **A C that stops right after a call.** The import no longer runs Ghidra's "Non-Returning Functions - Discovered" (TOOL_CONTRACTS §18 W14): it took Keil's runtime for routines that never return and cut off their callers' code. A project made before stays as it is. Where a function's C stops after a call, look at `no_return` on the callee first. A review marks a routine that really does not return by its signature (`ghidra_signature` with `no_return`), with the evidence in its plate.

## 3b. An ENE 8051 image (family ene-8051: ENE 904x, 905x, 9800 series)

ENE's ECs also run an 8051 core and are Keil C51 builds. TOOL_CONTRACTS §18 W13 is the rule; this is what it means for a review.

From 3a, these hold: C51's conventions, the switch tables (`?C?CCASE`/`?C?ICASE`), the inline operands after a call, a far-call thunk read as a call to its target, and the paragraph on routines that do not return. These do **not** hold: the signature at 0x40, the 32 KB banks at 0x8000, `?B_SWITCH`/`?B_RESTORE`/`?B_CURRENTBANK`, the IT83xx register names, and the vectors `Isr_Int0`…`Isr_Timer2`. E1 does not hold either (the crt0 `.data` extent, the byte +0x8D): W13 gives the extent and the identity, as below. E2's rule holds: the run-time area is described from the code only, never from one dump's values.

- **What the image is.** No datasheet of these parts is at hand, and the image names no part number. `ghidra_create` answers the family `ene-8051` and `build` (the record at 0x0F82: date and series). Read the part on the board from the board itself (the chip's marking, the boardview), never from the image.
- **The name.** At creation the module is named after the firmware's project (`FDQ51-…`, `ENE-<series>-…`). The project name is the same in every version, so it is no version. Before the first publish, replace it with chip, model and board (`KB9542 EC (Alienware m17 R3 LA-J521P)`; C5, E1a). Tell the builds of one board apart in the catalogue (`code_catalog_link`, version), never in the name. A name the review gives stays.
- **Pages, not 32 KB banks.** Page p is the image's 16 KB from 0x4000·p. Pages 0–3 stand at their own addresses; page 4+n is the overlay `BANK<n>`. One of the first four is the window that shows any page. Its place depends on the register the stubs write:
  - XDATA 0x1001: the window is 0x0000–0x3FFF (the Dell images);
  - XDATA 0x1003: the window is 0x4000–0x7FFF.

  Check which one your image's stubs write before reading any address in the window. The other three of the first four pages are common. Addresses stay offsets in the image (E3).
- **Calls across pages** go through `BankCall_Page<p>` and back through `BankReturn`. Each far-call row is a thunk of its target: name the target, never the thunk or the stub. `far_calls_not_read` lists the rows the import left as code. Read each before saying a routine has no caller.
- **`window_calls` are unproven.** A call or jump from a common page straight into the window shows as going to the window's own page, but which page is selected there is not known. Before a plate, a name or a record row relies on one, prove the page from the code before it: the last write to the page register on every path. Otherwise write "page not proved" in the plate.
- **Interrupts** are the `LJMP`s at 0x8003 + 8·k, named `Isr_Vector<k>`. The name says no cause, and none is assumed.
  - Rename a handler only when its code shows what raises it (the register it acknowledges, the source it reads), and put that evidence in its plate. The number stays in the new name (E11): `Isr_Vector<k>_<Purpose>`.
  - A handler of several vectors lists them in its plate.
  - `vectors_not_read` lists the places that hold no vector; check what code lies there.
  - The 8051's own places 0x0003–0x002B are no vectors on these parts.
- **The irq_map record** has one row per handler that is not empty: `irq` = k. Where the cause is not known:
  - `source` is "not known", `source_status` `unverified`, confidence `inference`;
  - `enabled_by_firmware` takes the value the code shows. Where the code shows none, write false, with "enable not found" in the row's note.
- **Registers have no names (E8).** There is no map. Neither an ITE name nor a name from the KB3930 datasheet stands on a register of these parts. A register is read by its address (`Reg_F01028`). Its `eol` comment says what the code does with it: the bits, the effect, "inference".
  - A role proved from several uses goes into the register's comment and into the report, for EC Manager to collect. It never becomes a label by the review's own hand.
  - The volatile blocks are XDATA 0x0000–0x2FFF and 0xFC00–0xFFFF, ranges read from use; 0xE800–0xFBFF is RAM. An access outside them is evidence of neither.
- **The run-time area.** Where the code computes its records (0x80·n plus a base), the area from that base to the end of the image is no part of the module. The base is 0x27000 on the Dell images and 0x1F000 on the Acer GH51G. The image includes the page the records stand in, also where that page comes after the last called page.
  - Describe the area only from the code that reads and writes it, in the `eflash_area` record (E2).
  - A file with a non-FF byte there is a chip read; one with none may be either.
  - Without that routine the answer warns `ec_runtime_area_unknown`: a chip read and a BIOS copy of one firmware may then be two modules.
- **What lies after the image** (`after_image` in the answer) is not the module's and is not described.
- **`ec_image_incomplete`** warns that a far-call row points past the module's end: the file may be cut short. Get a full read before reviewing.
- **0x0F80–0x0F81** are a flag the firmware writes itself (AA AA on the Dell images). For the identity they count as FF where they hold FF, AA or 00.
  - `rewritten` in `ghidra_create` says what the file held, `read` gives the file's bytes, and `ghidra_bytes` gives the module's FF FF.
  - Find the code that writes the flag and the code that reads it before you describe what it does.
  - A value the code never writes is a finding for the report.
- **Library functions**: only the kind `toolchain` (Keil's runtime). `ite` is neither offered nor linked: a short body can be the same bytes in both families, while an address in it is another register. A function only ENE images share stays the module's own.
- **Long lists.** `window_calls` and `far_calls_not_read` give the first 200 entries and a `…_count`. When the count is larger, say so in the report; do not treat the first 200 as all. `vectors_not_read` is always whole.

## 4. What a review makes of the code (additions to the common rules, §3)

**Rule 1: names, not constants.** Most constants here are hardware registers.
- **E8.** A register gets its name only from the label ApplyItEc put at its address, which comes from the map. Never name one from memory or from another chip's datasheet. Give every register write an `eol` comment: the register, the bits set or cleared, the effect. A register with no label is `Reg_F0xxxx`, with "unmapped" in its comment. `GCTRL_WNCKR` written with 0 is a wait or sync step, not a state change. Its comment is "delay: N writes"; no time unit is claimed. Keep `Reg_F0xxxx` even when its position makes the role obvious (GPDRD between GPDRC and GPDRE). The comment says "by position, inference". List it in the report with the code that shows its role. EC Manager passes names on to the map.
  Why: IT8xxx generations move blocks around, and one wrong register name poisons every caller. Of the 215 registers this firmware touches, 60 are not in the map.
- **E8a.** When the code uses a register in a role its map label contradicts, the code wins. Leave the label. Write the real role in the `eol` comments with "map label wrong", and report the address, the label, the real role and the evidence (a table, a recurring access pattern). Never rename a register label yourself; EC Manager gets the map corrected.
  Why: the map was built for IT8320. On IT8227E, 0xF01C00–07 are SMBus channel A's HOSTA…PECERC (the older ITE layout), but they are labelled as SMBus timing registers.
- **E9.** Host command bytes (KBC 0x60/0x64, PMC1 0x62/0x66, PMC2 0x68/0x6C), EC RAM offsets, SMBus addresses and SCI query numbers are each an enum with a tag: `EC_HOST_CMD`, `EC_RAM_OFFSET`, `SMB_ADDR`, `SCI_QEVENT`. A member gets a name only from what the code does with the value (N4). An unknown one is `Cmd_0xNN_Unknown`. An `SMB_ADDR` member holds the 8-bit wire value the driver passes (bit 0 = R/W) and carries the 7-bit address in its name: `SmbAddr_Charger_09 = 0x12`.
- **E10.** A bit tested or set on a register gets its meaning in an equate or a `pre`/`eol` comment, never a bare `& 0x40`. A register whose bits the register registry names (the GPIO data registers GPDRA…GPDRJ: their pins and package pins, learned from a board's boardview) comes typed with the chip's structure, `GPDRB_IT8227E`, so the C reads `GPIO_GPDRB.GPB1`; a board review gives it the board's type with the nets (`GPDRB_NM_D562`), which the pass never overwrites. Other registers have no bit names: give the bit number and the effect the code shows, and mark a meaning you inferred "inference". A pin a board's boardview shows that the registry lacks, or contradicts, goes to EC Manager for the registry. 
- **E10a.** The NDS32 core system registers (`mtsr`/`mfsr`: INT_MASK, IVB, PSW, IPSW, ILMB, DLMB …) are not in the map. Name them as the Andes ISA does, with "Andes ISA" in the comment, and treat a field's meaning as an inference unless the code proves it.
- **E10b.** Before writing "never written", "never enabled" or "never read", look past `ghidra_xrefs`. Search the module for the address as four little-endian bytes (a table or a descriptor may hold it), and look for every way the code can reach it: on NDS32 `sethi` + `ori`/`addi` and $gp, on an 8051 `MOV DPTR`, direct addresses and `@R0`/`@R1` with P2; on both a base plus a displacement or an index, a copy loop over a range that covers it, and stores of each width that overlap it. Run `ghidra_gaps` too: a store in bytes nobody decoded has no xref. On NDS32 also read `gp_loops` and `gp_references_kept` in the answer of `ghidra_ec_reapply`, which gives both at every call, and follow the `DATA` references of `addi.gp`: a pointer handed to another function or stored to memory is in neither list. If the search is not complete, write "no write found", not "never written".
  Why: xrefs miss an address read from a table and a store through a computed pointer. Conclusions drawn from xrefs alone were wrong on NM-E681.
- **E10c.** After a loop that steps a pointer, take the address of an access from the instructions, not from its reference: work out the register at the loop's exit. The reference can show the address of the second round. Example, NM-D562 0xAACA: the loop runs until `a0` is 0x80322 and the store writes there, while the reference says 0x80324.
  Why: a wrong reference puts a write on a neighbouring RAM byte, and the plate and the record of both bytes follow it.

**Rule 3: names.**
- Function names are CamelCase with a subsystem prefix. One underscore may separate a channel or instance (`SmbChB_ReadWordPec`, on an ENE chip `SmbCh1_ReadWordPec`, `PwmCh2_SetDuty`). The prefixes: `Gpio`, `Timer`, `Wdt`, `Clk`, `Eflash`, `Smb`, `Adc`, `Pwm`, `Fan`, `Kbs`, `Kbc`, `Pmc`, `Espi`, `Acpi`, `Sci`, `Batt`, `Chg`, `Pwr` (power sequencing), `Pdc` (USB-C power-delivery controller), `Therm`, `Led`, `Kbl`, `Intc` (interrupt controller), `Dbg` (debug log), `Hook` (an empty or board-specific hook), `Task` (the cooperative event scheduler and its handlers, not RTOS tasks), `Exc` (exception bodies), `Util` (RAM-only or data helpers with no subsystem: compare, copy, clear), `Hw` (a peripheral not yet identified, renamed once it is).
- Pin polarity through a table (debounce, wake): read which field the code calls for which level in the disassembly and the field order in the struct, and say the pin level ("runs when GPB1 goes low"), never only the table's level: the debouncer of this firmware inverts active-low inputs, so its OnHigh runs on a low pin.
- **E11.** A handler keeps the number ApplyItEc gave it: `Isr_Irq<NNN>_<Purpose>`, `Isr_Lvl<N>_<Purpose>`. Never drop or change the number.
  Why: the number is how a handler is checked against the dispatcher table.
  The body a stub calls is `IntcIrqNNN_<Effect>` (`IntcIrq058_MaskAck`), keeping the number. The IRQ list in it83xx-irqs.tsv carries a `status` like the register map: `firmware` entries come from the IT8227E firmware (`it8227e-irq-overrides.tsv`: IRQ 160 is SMBus channel E, IRQ 25 serves PM1 and PM2 together), `unverified` ones are IT8320 names nobody has checked — an Isr_Irq plate says which, and names the module's own chip when it is not an IT8227E. On IT8227E IRQ 27 (PMC2_IN) is an empty stub. `ghidra_ec_reapply` brings an older module's register labels, register comments and ISR plates up to the current maps. It replaces only text that is word for word its own, and lists in `kept` what a review changed. E8a applies to IRQs the same way it does to registers.
- **E12.** Names the image itself holds come first: debug strings, command tables with text.
- **E12a.** Public texts, the records' rows and notes among them: ghidra-review, C5.

**Rule 2: structures.** Pin descriptor tables, command tables and the EC RAM layout are structures. Prove every stride and field from the code that walks them. The publish shares a type that is new, with its library (TOOL_CONTRACTS §16.1 L1), or identical to the shared one by itself; one that differs stays the module's, and `type_conflicts` lists it. An edit of a type the module holds from the archive makes it the module's own, and the `ghidra_type` answer says so. A chip's type the module holds as its own and the archive holds the same is taken with `take_shared` by the review — that is the EC review's step; nothing is converted by itself.

**Rule 2a: chip types and board types.** A type that describes the chip or a standard (a register's bits, a keyboard-controller command, an SMBus protocol or status) is written the same for every board, with the library `ite`, `ene`, `andes` or `standard:<name>` (`standard:i8042`, `standard:smbus`): its description and its member comments name no board, no address and no function of this firmware. An ENE chip type carries the part in its name (`KB9542_…`) once the part is read from the board; until then it stays the module's own. What this firmware does with a value goes in the plate of the function or in the record row. A type that describes the board (its event codes, flag bytes, pin nets) takes the board's suffix (`EC_EVENT_CODE_NM_E681`) and the library `board:<board>`; no other board takes it. The types that exist are not renamed for it all at once. A differing type of the chip, a standard, a vendor or this board's own `board:<board>` may be proposed to the archive (`ghidra_type_propose`); one that differs because the boards differ is not proposed but becomes this board's, under its suffix.
  Why: the server shares an EC type only when it is identical everywhere, descriptions and comments included. One remark such as "handled by the function at 0x1234" on a keyboard command makes it another type, so it is not shared and the next review does the same work again.
- A fact checked on one chip only is not written as true for its relatives. Say which chip it was read from ("IT8227E") in the function's plate or the record row, or leave it out; never in the type's own text, which would make it another type.
- Before writing a chip type, read the shared one (`ghidra_type_definition`). If it fits this chip, take it unchanged (`take_shared`). Never take one whose text names another board.
- The server refuses a type of another board, and one made of it (`other_board`, TOOL_CONTRACTS §16.1 L7). It goes by the type's library and by the boards the catalogue knows for this module, so name the board first (E1a). Then follow the refusal: correct a wrong library with `ghidra_type_library`; propose a chip's type with a type of the chip or a plain number where a board's stands (`board_member` warns the writer of such a type); else define this board's own type under its suffix.

**Rule 8: records.** The six records — irq_map, host_commands, ec_ram, smbus_peers, gpio, eflash_area — are tables written with `ghidra_set_record`, never `###` subsections of the description; `Interactions` describes them in prose only (what talks to what, and what the tables leave out). Read a record's columns with `ghidra_records {record}`. Every row carries confidence: `established` when the code shows it, `inference` otherwise, with a note saying what it rests on. Code columns take an address inside a function, data columns an address in memory; computed columns (ec_ram.address, smbus_peers.address_8bit) are never written. Refs name rows by key; a ref to a row not yet written is a warning. Fill a record as you go with `upsert`; rows without a status leave it partial. Close each as `complete` (plus a note for what the rows leave out) or `none` with the reason. The review is not complete while a record is neither.

Where a remark goes: the record's `note` is the only text the app shows about the table as a whole: first say what the table is for a reader who does not know EC chips (e.g. "Commands the computer's own software writes to the EC's I/O ports to ask it for something"), then what the rows cover (or why there are none). What is not yet checked goes in the record's `not_checked` (null clears it when the record is complete). A gap or caveat of one row goes in that row's `note`; one that holds for a whole port pair or gpio group goes in `branch_notes` of that branch. A defect goes in `Known problems`, not in a record. Write branch and row notes as full sentences for a reader who does not know the chip: say what the branch is (e.g. "Ports 60/64 are the classic keyboard-controller interface of a PC") before what it lists and what is missing; no shorthand like "commands this pair takes". Every row carries a `label` (up to 40 characters: what the row is, not how). To change some columns of an existing row use `patch` with the key; `upsert` replaces the whole row.
1. irq_map: IRQ → handler (and body) → source → enabled → task slot → what it does.
2. host_commands: port pair, mode, command byte (and sub-command) → handler → effect, data in and out, events raised, EC RAM rows touched.
3. ec_ram: offset → width → name → writer → meaning → values → code that reads or writes it.
4. smbus_peers: channel (`A`–`E`; on an ENE chip `"0"`–`"5"` as text, the index by which the firmware picks the register block) and 7-bit address (`mailbox` or `runtime` with a note when there is none fixed) → device → PEC → commands. On an ENE chip a channel past 5 is reported, not forced into a row; on another series than the KB9542's, check which register block each number picks before using the numbers, and give the block's address in the note. Where the schematic numbers the bus otherwise, the note gives the schematic's name.
5. gpio: the pin by port and bit as its registers address it (`GPD3` = GPDRD bit 3), never read as a BGA ball; a keyboard-scan pin used as GPIO by its scan name (`KSO7`, `KSI0`). On an ENE chip the pin is its number in hex (`GPIO2D`), a scan pin too, with the scan name in the note. A pin past `GPIO7F` (possible on the 905x and 9800 series) is reported, not forced into a row. The board's net goes in the `net` column (an EC firmware is built for one board, so the net is part of the reading), taken from that board's schematic and boardview as named there; the package pin number goes in the row's note ("NM-D562: pin 30"). A role taken only from the net name is inference and the note says so. In every comment, plate, note and description text a pin is written as its board net with the pin in brackets: `DCIN_ATTACHED_EC (GPI3)`, `SUSP_N (GPC6)`, `PBTN_OUT_N (GPF1)`; a bare `GPI3` only where the pin has no net in the gpio record, or where the text is about the register bit itself (`GPDRF bit 0`). The same for a RAM address: a variable that has a real name is written as the name with the address in brackets, `gAdapterClass (0x8022F)`, `gEcRam.Pwm7DutyLow (EC RAM 0x40)`, an element as `gAdcCh7History[1] (0x80326)`; a placeholder name (`gUnk…`, `UnknownNN`, `UnkFlagsNN`, `DAT_…`) does not count, and such an address stays bare. A function name never holds a pin index (`J5`, `Kso4`, `Gpio2D`): it names the signal by its net in CamelCase without `EC_`, `_R`, `_N` (`GpioEnableVrOn_S5ToS0` for EC_VR_ON on GPJ5).
6. eflash_area: every address past the extent that the code reads, writes or erases → writers, readers → format → host commands that reach it → meaning, only from the code (E2).

**Rule 9: groups.** Common rule 3, V16 and X9 apply, with two differences. What several subsystems share goes in the group `Shared`, not outside every group, so every named function (stubs included), RAM global, type and enum is in a group. An EC review is not complete, whatever the records and review levels show, while any named function, global, type or enum has no group; check with `ghidra_groups` before the last publish. A closed module is not reopened for groups alone, but it is not called fully reviewed while it lacks them, and gets them the next time it is taken.
- The groups follow NM-D562's set (its 33 groups, `Shared` and `Stubs` included). A sibling board repeats them, and adds a group only for a subsystem NM-D562 does not have (for example the USB-C PD patch loader).
- A field type of a structure joins the group of its container (EC_RAM → EcRam). A pin type follows the gpio rule: the same net is in the same group on every board.
- A carry between two boards' firmwares (pairs of `ghidra_similar_match`) carries no groups; a carry between two builds does, except a group with a member that has no place (`unplaced`). After any carry, check `ghidra_groups` and fill what is missing in the same pass.
  Why: NM-E681 reached 825 full functions and six complete records with no entity in any group, and so was reported finished when it was not.

## 5. Library functions

The Nds32 registry is separate from the x86 one. Its kinds:
- `toolchain`: the compiler's runtime: libgcc/newlib from the Andes toolchain (memcpy, memset, division, shifts) in an NDS32 image, Keil C51's `?C?` routines (`?C?CCASE`, `?C?ICASE`, `?C?IMUL`, …) in an 8051 image;
- `ite`: ITE EC SDK or kernel code that is the same across ITE builds. It depends on `toolchain`. `ite` entries are for ITE images only; an ENE module has the kind `toolchain` alone (§3b).

There is no source to cite. The evidence is a byte-identical body in another EC build, or the routine's standard semantics read from its instructions, and it goes in the plate. Code that touches this firmware's own state is the firmware's.

## 6. Origin

The firmware belongs to the board's vendor (often the ODM), not to ITE, unless its code matches an `ite` entry. "ITE8380-EC-V0.00" names the chip family and SDK version, not the author. `vendor` comes from the image's own strings or a byte match (D6).

## 7. Work in a shared module

An EC image is one module of about 1000 functions. It is reviewed in batches, and batches may run at the same time under one lease.
- **E13.** A batch writes only in the functions its task lists: names, signatures, locals, comments, equates, labels. A callee outside the list is read, never written. A name it needs goes into the report as a proposal. A callee's `FUN_` left in a batch's C is not a gap of that batch; X1 counts only what the batch's own writes can remove. The rodata tables the listed code indexes belong to the batch only when the task lists them.
  Why: nothing on the server keeps two batches in one module apart. Batches run bottom-up so callees are mostly named before their callers are read.
- **E13a.** A batch finishes every body it lists to `full` (common rule 4), wrappers and hooks included; a body over 48 instructions with a plate and no step comment stays `partial` ("comments"). This was missed in 3 of 6 batches.
- **E14.** Types and enums (equate enums included), `ram` globals and the description are written only by the batch whose task says it owns them. Other batches propose in their report. Running `ghidra_xrefs` on every RAM byte a batch touches costs more than it gives. A batch names a RAM global only when its task names that address as owned; otherwise it proposes. The same holds for groups (`ghidra_group`, common rule 3): the owning batch puts its subsystem's functions, globals, types and enums in a group with a description, each as it is named (`group` on the naming call). The coordinator has the proposals applied at the checkpoint, by a batch or a reviewer whose task lists them one by one; whoever checks them did not write them. A constant that the C prints as a nearby label (`SmbChanPinsInAltFunc` in place of 15000) is a pointer-typed parameter of the callee. Report it; the callee's batch types the parameter.
- **E15.** A batch never calls `ghidra_publish`, `ghidra_done`, `ghidra_forget` or `ghidra_function_locals_reset`. The coordinator takes the lease, publishes at checkpoints and closes the module; letting a published module's project go (`ghidra_forget`) is the administrator's. In a single review session the coordinator is the lead, and these are the only writes it makes.
  Why: a publish takes in the other batch's half-done work, and `done` ends the lease for everyone.

## 8. Another build of the same firmware

A reviewed build starts the review of another build of the same firmware (G7–G11 below); a reviewed firmware for another board starts one for the same chip (G12–G14). A new firmware nobody has reviewed is read from what its first `ghidra_publish` stored, so publish it once before matching.

**On an 8051 the matching does not work.** `ghidra_sibling_match` and `ghidra_similar_match` compare NDS32 code only and refuse two 8051 modules. There E16 and G12 do not apply, and E18 takes their place; the other rules hold.

- **E18.** Between two 8051 modules, write the pairs yourself: read both functions of each pair, then give the list to `ghidra_sibling_transfer` as `pairs`, with `dry_run: true` first. Start with functions found by the same bytes (`find_bytes` on a stretch without addresses) or the same strings and registers. If the transfer refuses the source's revision as an older document, take the source and publish it again (`ghidra_take`, `ghidra_publish`), even with nothing changed.
  Why: no tool checks these pairs, so a wrong one puts a function's name and comments on other code. An older document kept places by their offset inside a bank, and two functions at one offset became one.
- **E19.** In an 8051 module's texts (comments, plates, the description, the text columns and notes of records, the reasons of names and signatures) write a code address that is not a function's name as `CODE 0x…`: "the table at CODE 0xA92C". In a range or a list every number has its own `CODE`. Write an XDATA byte as a bare `0x…` or as `EC RAM xxh`. Call a function by its name; its address in a link `[Name](0x…)` or in brackets right after the name needs no `CODE`. A record column that takes code addresses (`handler`, `callers`, `accessed_by`) holds them bare: its kind says what they are.
  Why: code and XDATA use the same numbers on an 8051. A carry to another build moves the code addresses in the texts and has only the word `CODE` to tell them from RAM; without it a RAM address was moved, or a code address was left at its old place.
- **E16.** Pair two builds only when `ghidra_sibling_match` finds the shifts in runs and leaves few functions `unpaired`. A firmware for another board is not another build, even of the same chip.
  Why: the carry places every name by the pairing; two firmwares that only share an SDK pair their library functions, and the board's own code gets names from a different machine.
- **E17.** After a carry, the coordinator assigns `changed_functions` and the `target_only` functions as batches of their own (E13). They are the only new review work in the build.
  Why: everything else is the source's code at a new address, and the carry has already placed its review.

### Another build of a reviewed firmware

Two builds of one EC firmware share most of their code at shifted addresses.
Do not review the second from scratch: `ghidra_sibling_match` (`module` the
new build, `source` the reviewed one) pairs the source's last published
revision with the new program function by function — `identical`,
`relocated`, `changed`, `unpaired` — and `ghidra_sibling_transfer` carries the
review there: the functions the new build's analysis lacks, then names,
signatures, locals, data, equates, comments, groups, records, interfaces,
origin and the description, each at its paired place.

- **G7.** Run `ghidra_sibling_transfer` with `dry_run: true` first, then under the lease; publish only after the follow-up below.
  Why: the answer lists what was carried and what was not; the review is the source's until someone reads it in the new build.
- **G8.** After a carry, review every function in `changed_functions` as new work, re-read each place in `comments_naming_moved_addresses` and glance over `comments_with_placed_addresses`, settle every `conflicts` row by hand, read each text in `numbers_left_as_written` (8051: a bare number or a name Ghidra made that the carry left as it was; where it means code, write the new build's address with `CODE`, E19), and remove the plate line "The function changed in this build" once a function is checked.
  Why: a changed function gets only its name, signature and that plate; a comment that names an address still names the source's.
- **G9.** Leave a function only the new build has (`target_only` in the pairing) to a normal review; never delete it to match the source.
  Why: the carry never deletes, and a function only one build has is a real difference between them.
- **G10.** Re-run `ghidra_sibling_transfer` after the source publishes again, instead of copying its changes by hand.
  Why: the new build remembers the revision it carried, and a re-run carries only what changed since, over what it wrote before, never over the new build's own edits.
- **G11.** To keep a name or comment the analysis gave the new build against the source's, change it to a word of your own; setting it back to the analysis's value does not keep it.
  Why: the carry treats what the analysis gave as no one's decision and writes the source's over it. A value equal to the analysis's is not part of the review, so a later carry overwrites it too.

### Another board's firmware for the same chip

Two boards' EC firmwares for one chip share subsystems, not builds: no shift
places them. `ghidra_similar_match` (`module` the new firmware, `source` the
reviewed one) proposes the pairs from what the code does — registers, RAM,
constants, calls, pointer tables — with a `score`, `found_by` and `evidence`
each, and the data map; it reads both last published revisions and names
neither. Its answer is the pair list `ghidra_sibling_transfer` takes
(`pairs_file` keeps it on the server; `current: true` makes that list the one
`ghidra_sibling_hint` reads for the module).

- **G12.** Read both functions of a `similar` pair before carrying more than its name, and give every pair you settled back as `confirmed` or `rejected` on the next `ghidra_similar_match`.
  Why: a `similar` pair is a proposal from features; a confirmed pair anchors the matching and grows it along the calls, a rejected one is never proposed again.
- **G13.** Carry `similar` pairs with `similar: "names"`, and read each one's partner with `ghidra_sibling_hint` (`c: true` for its C) while you review it. A plate an earlier full carry wrote is the source's: replace it with the target's own.
  Why: the source's plate and comments describe the source's board — its nets, values and callers — and cleaning them out of the target costs more than writing the target's own; the name and signature are what carry true.
- **G14.** After a carry from another board, search the target for what belongs to the source: its board name, its net names, and addresses and function names that are not the target's. Look in plates, step comments, data and register comments, and the field notes of types. Correct each from the target's own code and boardview, or remove it.
  Why: a carried text stays true only for the source. Dozens of such comments were found on two reviewed boards, and port types that named another board's nets.
