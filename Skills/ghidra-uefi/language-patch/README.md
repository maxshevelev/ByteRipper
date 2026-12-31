# The language patches and the decompiler patch

Thirteen patches, applied together by `Scripts/make-patched-ghidra.sh` to a copy of
a stock install. The stock install is not touched.

A module may be published only from a Ghidra with every patch its last
publish had. A patch that replaces another under a new name or version
(`enum-values-2` replaced `enum-complement-1`) is listed in
`GhidraHost.supersededPatches`, or every module published with the old one
is refused.

`descriptor-tables-1.patch` changes Ghidra 12.2's
`Ghidra/Processors/x86/data/languages/ia.sinc`. `Scripts/make-patched-ghidra.sh`
applies it to a copy of a stock install and compiles `x86.sla` and
`x86-64.sla` there. The stock install is not touched.

## What it corrects

The stock model of `SIDT` and `SGDT` is one store of the operand's size:
`m32 = InterruptDescriptorTableRegister();`. The instruction writes more: a
2-byte limit, then the base (4 bytes in 32-bit code, 8 in 64-bit). The upper
half of the base is never written in the model, so the decompiler either prints
the base in pieces or loses it. `LIDT` and `LGDT` hand over the first 4 bytes
in the same way.

| instruction | stock | patched |
|---|---|---|
| `SIDT`, `SGDT` | one store of 2, 4 or 8 bytes | limit stored at +0, base at +2, by `…TableLimit()` and `…TableBase()` |
| `LIDT`, `LGDT` | `…TableRegister(m32)` | `…TableRegister(limit, base)`, base 3 bytes with a 16-bit operand |

The 16-bit `SIDT` and `SGDT` store a 4-byte base. Intel's manual leaves the
fourth byte to the processor; this reads what QEMU records of real hardware. The
instruction text is what stock prints. Bytes, lengths and decoding do not change.

## What depends on it

- The language id and version stay as they are, so a project opens on either
  Ghidra without an upgrade, and takes the patched p-code at once.
- A stock Ghidra opens the same project and prints the old C. Three things tell
  them apart, because the folder's name and the owner's jar do not: the marker
  `byteripper-language-patch`, whose hashes the doctor checks; `language_patch`
  in the owner's `hello` and in the artifact; and `-lang-descriptor-tables-1` in
  the recipe id. A publish from a stock Ghidra over a patched recipe is refused.
- At a new Ghidra version the script stops, because `ia.sinc` is another file:
  read the patch against it, then make a new patch and a new id.

# The decompiler patch: 32-bit x86 stack parameters

`stack-params-1.patch` changes `ParamEntry` twice, in the decompiler's C++
(`Ghidra/Features/Decompiler/src/decompile/cpp/fspec.cc`, `fspec.hh`) and in
the Java that computes a signature's storage
(`ghidra/program/model/lang/ParamEntry.java`, from the install's
`SoftwareModeling-src.zip`). The script builds the decompiler from the
install's own sources into `Ghidra/Features/Decompiler/os/<os>/decompile` and
puts the compiled class into `SoftwareModeling.jar`.

## What it corrects

On 32-bit x86, cdecl and stdcall pass every parameter in 4-byte stack slots and
align none of them further: a `UINT64` takes the next two slots. Stock Ghidra
aligns a parameter on the stack to its data type's alignment, and the x86
compiler specs give an 8-byte integer an alignment of 8, as a structure member
needs. So a `UINT64` after an odd number of slots skips one, and it and every
later parameter are read 4 bytes too high.

FatPei shows it in `EFI_PEI_FILE_ACCESS_PPI.Open(This, FileName, Handle, Mode,
Attributes, …)`, `Mode` a `UINT64` in the fourth place: stock prints
`Open(FileAccess, FileName, &Handle, 0x2000000000, (UINT8)Volume, …)`, the
patched decompiler `Open(FileAccess, FileName, &Handle, 1, 0x20, …)`. Of the
module's 33 functions, the three that call `Open` are the only ones whose C
changes.

| place | stock | patched |
|---|---|---|
| `UINT32, UINT64, UINT32` | `Stack[0x4]`, `Stack[0xc]`, `Stack[0x14]` | `Stack[0x4]`, `Stack[0x8]`, `Stack[0x10]` |
| a call through a function pointer | the same holes | the same slots as the callee's code reads |

The correction applies to a stack entry with 4-byte slots in a language that
has an `ESP` register: 32-bit x86. 64-bit x86 has 8-byte slots and is not
changed. Whether ARM32 needs the same is not known yet, so it keeps stock
behavior. Registers are not changed.

## What depends on it

- It has a marker of its own, `byteripper-decompiler-patch`: the patch's id,
  then the hashes of the decompiler and of `SoftwareModeling.jar`, which the
  doctor checks. `decompiler_patch` in the owner's `hello` and in the artifact,
  and `-decomp-stack-params-1` in the recipe id, tell its C from stock's. A
  publish from a Ghidra without it over a recipe with it is refused.
- A project's environment does not name it: it changes the C printed, not the
  program kept, so a project made on either decompiler opens on the other.
- The owner moves a signature's own parameters into the right slots itself
  (`aligned` in the answer, storage written explicitly). With the patch the
  convention already puts them there, so a new signature keeps the convention's
  storage. Signatures set before keep the explicit storage they were given.
- At a new Ghidra version the script stops, because `fspec.cc` is another file:
  read the patch against it, then make a new patch and a new id.

# The decompiler patch: named constants

`equates-1.patch` changes one action of the decompiler,
`ActionConstantPtr` in `Ghidra/Features/Decompiler/src/decompile/cpp/coreaction.cc`.
It is built into the same `decompile` as `stack-params-1`.

## What it corrects

The decompiler turns a constant into a pointer when its value is the address
of a symbol and the constant is copied, compared, added or passed where a
pointer could go. In an image based at zero a small constant often equals an
address in the code: IhisiServicesSmm's status 0x802B is also a jump target
inside its SMI handler. Once that target had a label, some 40 handlers printed
`(UINTN)&CommandLookupDone` for the status, although each `MOV EAX,0x802b`
carried the equate `IHISI_STATUS_BUFFER_RANGE_ERROR` and no reference to the
address was left (issues 7d8fd720, 7a68b7e1). An equate does not stop the
rule: it is applied to the constant before type recovery, and the rule never
looks at it.

With the patch the rule leaves alone a constant the program names with an
equate. A constant without one is treated as before, so real pointers to
globals, and pointers in modules based at their link address, do not change.

| constant | stock | patched |
|---|---|---|
| `0x802B` with an equate, a label at 0x802B | `&CommandLookupDone` | `IHISI_STATUS_BUFFER_RANGE_ERROR` |
| `0x802B` with no equate, a label at 0x802B | `&CommandLookupDone` | `&CommandLookupDone` |

## What depends on it

- The marker `byteripper-decompiler-patch` names the decompiler patches on
  its first line, `stack-params-1+equates-1+enum-values-2+volatile-bitfields-1`.
  `decompiler_patch` in the owner's `hello` and in the artifact carries the
  same text, and the recipe id reads
  `-decomp-stack-params-1-equates-1-enum-values-2-volatile-bitfields-1`.
- Like `stack-params-1`, it changes the C printed, not the program kept.
- At a new Ghidra version the script stops, because `coreaction.cc` is another
  file: read the patch against it, then make a new patch and a new id.

# The decompiler patch: enum values that are no member (enum-values-2)

`enum-values-2.patch` changes `TypeEnum::getMatches` in
`Ghidra/Features/Decompiler/src/decompile/cpp/type.cc`. It is built into the
same `decompile` as `stack-params-1` and `equates-1`, for every processor.

## What it corrects

When a value is neither a member of its enum nor an OR of members, the
decompiler tries the value's bitwise complement and, if that is named, prints
`~Member`. That reads right for an enum of flags and wrong for one of codes:
an EC's 1-byte host-command enum printed the bound 0x85 as
`~EcCmd_Flags80302_7A`, since 0x7A is a member and `~0x7A` is 0x85
(issue 54161725).

It also printed a value that is an OR of members as that OR for any enum,
which reads as two codes at once: a power-state enum printed the bound 0x34 as
`(PwrState_S3ToS0|PwrState_Unused04)` (issue ed3655a2).

With the patch an enum is taken for flags only when every member is a single
bit (zero allowed). An enum of flags prints as before: a member, an OR of
members, or the complement of one. Any other enum is a list of values: a value
prints as a member only when a member equals it, and otherwise as a number, in
the type's display format.

| enum, value | stock | patched |
|---|---|---|
| command codes, 0x85 | `~EcCmd_Flags80302_7A` | `0x85` |
| single-bit flags 0x02..0x40, 0x85 | `~(F40\|F20\|F10\|F08\|F02)` | `~(F40\|F20\|F10\|F08\|F02)` |

## What depends on it

- The decompiler marker and the recipe id name it after `equates-1` (above).
- It changes the C printed, not the program kept.
- At a new Ghidra version the script stops, because `type.cc` is another
  file: read the patch against it, then make a new patch and a new id.

# The decompiler patch: a bitfield written to volatile memory (volatile-bitfields-1)

`volatile-bitfields-1.patch` adds a rule, `RuleBitFieldVolatile`, to
`Ghidra/Features/Decompiler/src/decompile/cpp/bitfield.cc`, its printing to
`printc.cc` and `expression.cc`, and two exceptions to the implied-variable
test in `coreaction.cc`. It is built into the same `decompile` as the other
decompiler patches, for every processor, and adds the test
`datatests/volatilebitfield.xml`.

## What it corrects

A register of a chip is memory marked volatile. When such a register is typed
with a structure of bit fields, stock Ghidra prints a read of one field by its
name, but a write of one field only as the whole value: the decompiler turns a
volatile write into a `CALLOTHER`, and its bitfield rules look only at `STORE`
and at plain variables. An EC firmware that switches one GPIO pin prints the
mask instead of the pin.

With the patch a volatile write prints as an assignment to the field when all
of this holds: the written value is the value read from the same location,
with exactly one field changed; the read and the write are in one basic block;
nothing between them is another volatile access or a call. Anything else
prints as before, so the number and the order of hardware accesses stay
visible: two fields changed by one write, or a write of a value read
elsewhere, stay a whole-value write.

| code | stock | patched |
|---|---|---|
| `GPDRF &= ~2`, `pin1` is bit 1 | `gVar1 = GPDRF; GPDRF = (gpdr)((uint1)gVar1 & 0xfd);` | `GPDRF.pin1 = 0;` |
| `GPDRF &= ~6`, two fields | the whole value | the whole value |
| another volatile write between the read and the write | the whole value | the whole value |

A UEFI module's memory is not marked volatile, so its C does not change.

## What depends on it

- The marker `byteripper-decompiler-patch` and the recipe id name it last, as
  above. The recipe of every module changes at its next publish; the program
  kept does not, so nothing is decoded again.
- At a new Ghidra version the script stops, because `bitfield.cc` or
  `printc.cc` is another file: read the patch against it, then make a new patch
  and a new id.

# The decompiler patch: one field read from volatile memory (volatile-reads-1)

`volatile-reads-1.patch` is applied after `volatile-bitfields-1`. It changes
`expression.cc` (the test, and the reading of a bit field from a volatile
read), `printc.cc` (its printing) and `coreaction.cc` (the implied-variable
test), and adds the test `datatests/volatilebitfieldread.xml`.

## What it corrects

A volatile read is a `CALLOTHER`, and stock Ghidra always gives a call's
value a variable of its own. A register typed with a structure of bit fields
and read for one field prints as a copy, then the field of the copy.

With the patch the read prints in place, as the field of the register, when
all of this holds: the value read has exactly one use, a read of one bit field
(`ZPULL` or `SPULL`); the read and that use are in one basic block; nothing
between them is a call or another volatile access; the value's type is a
structure with bit fields. Anything else keeps the copy, so a value read once
and used twice still shows one read.

| code | stock | patched |
|---|---|---|
| one field of `GPDRF` tested once | `gVar1 = GPDRF; return gVar1.pin1 != 0;` | `return GPDRF.pin1 != 0;` |
| a branch on one field | `gVar1 = GPDRF; if (gVar1.pin1 == 0)` | `if (GPDRF.pin1 == 0)` |
| two fields of one read | the copy | the copy |
| a volatile write between the read and its use | the copy | the copy |
| a local the review typed `UINT8` | the copy | the copy |

ItEcNmD562's `PwrButtonPressEvent` (0xE77A) shows it:
`(GVar1 = GPIO_GPDRB, GVar1.ACIN_R == 0)` becomes `(GPIO_GPDRB.ACIN_R == 0)`.

## What depends on it

- The marker `byteripper-decompiler-patch` and the recipe id name it last.
  The program kept does not change, so nothing is decoded again.
- At a new Ghidra version, read it against the new `expression.cc`,
  `printc.cc` and `coreaction.cc` with `volatile-bitfields-1`.

# The decompiler patch: `} else` on one line (brace-else-1)

`brace-else-1.patch` is applied after `volatile-reads-1`. It changes one place
in `printc.cc` and adds the test `datatests/braceelse.xml`.

## What it corrects

The decompiler's if/else brace option places the opening brace, but `else`
always starts a new line, so the same-line style still prints `}` and `else {`
on two lines. With the patch, when the if/else braces open on the same line,
`else` follows the closing brace: `} else {`, `} else if (…) {`. With any other
brace option nothing changes. The exporter sets every brace option to the same
line (`ExportCode.decompileOptions`).

## What depends on it

- The marker `byteripper-decompiler-patch` and the recipe id name it last.
- At a new Ghidra version, read it against the new `printc.cc`.

# The decompiler patch: a shared store split back into its branches (split-store-1)

`split-store-1.patch` is applied after `brace-else-1`. It adds the rule
`RuleSplitMergedStore` (`ruleaction.cc`), run just before `RuleStoreVarnode`,
and the test `datatests/splitstore.xml`.

## What it corrects

A compiler often ends several branches with one shared store: each branch puts
an address in a register and computes a value, and one `sb` writes it. The
decompiler then prints a pointer select (`TargetPtr = &GPIO_GPDRJ; ...
*TargetPtr = NewValue;`), so a chip register's write never reaches the
volatile-bitfield rules. The rule moves the store into each branch when:

- the store's block has 2 to 4 entries, each from a block that goes nowhere
  else, and before the store it holds only MULTIEQUALs and operations without
  side effects; no INDIRECT guards the store;
- either the address is a MULTIEQUAL of constant addresses, at least one of
  them in a volatile range, or the address is one constant volatile address
  and the value a MULTIEQUAL of one-bit updates (`| bit`, `& ~bit`) of a read
  of that same register.

Each branch then writes a constant address, so the write becomes a direct
(volatile) write and prints as `GPIO_GPDRJ.BKOFF_N = 0x0;`. A store with no
volatile address is left as it was, so code without chip registers marked
volatile (UEFI modules) decompiles byte for byte as before.

## Known effect

Plain RAM writes inside one branch can print in another order than before:
Ghidra keeps no order between non-volatile globals there. The binary is the
same.

# The decompiler patch: a bit field of a RAM byte written in a branch (ram-bitfields-1)

`ram-bitfields-1.patch` is applied after `split-store-1`. It changes
`BitFieldInsertTransform` (`bitfield.cc`, `bitfield.hh`) and adds the test
`datatests/rambitfield.xml`.

## What it corrects

An EC firmware keeps its flags in RAM bytes typed as structures of bit fields,
and sets or clears one of them with a load, an `ori`/`andi` and a store through
a pointer register. When that happens in one branch, the copy into the global
is propagated away before the bitfield rules run, and the new value reaches
the global only as an input of the join after the branch. Stock then gives up
and prints the whole byte with a cast:

| stock | patched |
|---|---|
| `gEcRam.HostSysFlags = (HostSysFlags_NM_D562)((byte)gEcRam.HostSysFlags \| 0x80);` | `gEcRam.HostSysFlags.ResetCauseFdSeen = 0x1;` |
| `gFanTableFlags = (FanTableFlags_NM_D562)((byte)gFanTableFlags & 0xfc \| 0x80);` | three field assignments |

The patch takes that join as the written storage when all of this holds:
every read of the value is a join of the same global of the same size, it
comes into each join from its own block, nothing after it in that block calls
a function (a chip register read or write is no call) or touches the global,
and the value starts from the global's own value. A value computed from
something else stays a whole write.

## What depends on it

- The marker `byteripper-decompiler-patch` names it last on its first line.
  The decompiler's output changes, so a module's recipe changes and the next
  publish writes a new artifact; no redecode and no reapply is needed.
- On ItEcNmD562 (889159a7) 22 functions change, each only where a whole-byte
  write becomes field assignments. Five UEFI projects (EcFlashSmm,
  AmdNbioIOMMUDxe, AmdNbioIOMMURNPei, two PeiCore) decompile byte for byte as
  before, and every stock datatest still passes.
- A value written in a loop and read back by the join at the loop's head is
  not taken.
- About 40 whole-byte writes on that module stay as they were: the rule above
  does not take them, or stock leaves them whole without any branch
  (`AcpiEcPm1_ClearSciEvt`). Each is a case of its own to look at.

# The decompiler patch: a masked value a branch has shown to be zero (known-zero-1)

`known-zero-1.patch` is applied after `ram-bitfields-1`. It changes
`RuleAndCompare` (`ruleaction.cc`) and adds the test `datatests/knownzero.xml`.

## What it corrects

A compiler that tests one bit with `x & mask`, and branches when the result is
zero, knows the register holds 0 down that branch and uses it there in place of
a constant 0: an EC firmware stores it, passes it to a call, clears a counter
with it. Ghidra has the rule that puts the 0 in (`ActionConditionalConst`), but
`RuleAndCompare` first moves the comparison from `SUB(x) & mask` to `x & mask`,
and the rule no longer sees that the branch tested this value. Stock then
prints the register as the masked value:

| stock | patched |
|---|---|
| `SessionBit = gHostCmd47Flags._0_1_ & 0x80;` … `gKbdMcuCmd04Data = SessionBit;` | `gKbdMcuCmd04Data = 0x0;` |
| `SMFI_ECINDAR2 = StatusBusy & 1;` after `while ((StatusBusy & 1) != 0)` | `SMFI_ECINDAR2 = 0;` |
| `PmcSendByte(Port,gBattCmd3FFlags & 8);` in `if ((gBattCmd3FFlags & 8) == 0)` | `PmcSendByte(Port,0x0);` |
| `(ulonglong)((RadixOrFlags & 0x2000) + 0x30)` (BasePrintLib's pad character) | `0x30` |

The patch keeps the comparison on the masked value while another reader of it
lies down the branch where it is zero, and `ActionConditionalConst` could put
the 0 there: not a join, and not a copy that goes nowhere else. Once the 0 is
in, the comparison is simplified as before. A value used where the bit is set,
or reaching only a join after the branch, stays as it was.

## What depends on it

- The marker `byteripper-decompiler-patch` names it last on its first line.
  The decompiler's output changes, so a module's recipe changes and the next
  publish writes a new artifact; no redecode and no reapply is needed.
- On ItEcNmD562 (889159a7) 44 functions change. Where the masked value was
  a named local it is gone (it is 0 now); a few other locals merge
  differently and come back with generated names (`bVar1`), to be named again
  in the review. Stores of the 0 to RAM globals may print in another order
  than before: in GpuTempPoll the patched order is the machine's and stock's
  was not. Of five UEFI projects only EcFlashSmm changes, in one function
  (BasePrintLib's padding: `0x30`, `0x20` and `1` in place of the masked
  flag), so its next publish is a new revision for that alone. Every stock
  datatest still passes.

# The decompiler patch: a field of several bits written with a constant (multibit-fields-1)

`multibit-fields-1.patch` is applied after `known-zero-1`. It changes
`BitFieldInsertTransform::handleOrBack` (`bitfield.cc`) and
`RuleSplitMergedStore` (`ruleaction.cc`, `ruleaction.hh`), and adds the test
`datatests/multibitfield.xml`.

## What it corrects

An EC firmware writes a field of two or more bits with a clear and a set:
`andi 0xfb` then `ori 8` puts 2 in bits 3:2. Stock follows a constant into a
field only when the `|` sets every bit of it, so the write prints as the whole
byte. When the branches end in one shared store, as TaskPwrMainPoll's three
lighting types do, the store is not even in a branch, and `split-store-1`
moved such a store back into the branches only for a chip register's one-bit
updates.

| stock | patched |
|---|---|
| `gEcRam.HostFeatureFlags = (HostFeatureFlags_NM_D562)((byte)gEcRam.HostFeatureFlags & 0xfb \| 8);` | `gEcRam.HostFeatureFlags.LightType = LightTypeProjectIdLow;` |
| `gLedLogoFlags = (LedLogoFlags_NM_D562)((byte)gLedLogoFlags \| 0x81);` | `gLedLogoFlags.LogoOffKept = 0x1;` `gLedLogoFlags.LogoLedOff = 0x1;` |

A value `(V & c) | k` is followed into a field when every bit of the field is
cleared by `c` or set by `k`; the field then holds `k`'s bits, printed as a
member of the field's enum when it has one. A store the branches share is
moved into them also when it writes one RAM byte typed with bit fields and
each branch's value is `V | k`, `V & c` or `(V & c) | k` of that byte,
read from the store's own address space. A wider
global is left as it was: its joined writes already print as fields, and split
they did not.

## What depends on it

- The marker `byteripper-decompiler-patch` names it last on its first line,
  so a module's recipe changes and the next publish writes a new artifact.
- On ItEcNmD562 (889159a7) five functions change: TaskPwrMainPoll,
  UsbChgPortUpdate, PwrPsysLimitAdapterB, EcRamReq3B_SetKbdMcuMode and
  KbdMcuSyncReg3FromHostMode. Whole-byte writes go from 21 to 7. Where the
  shared store was split, branches that stock printed twice now print once,
  and PwrPsysLimitAdapterB's writes print in the order the machine makes them
  (stock printed `gPwrPsysFlags` after the thermal globals). Five UEFI projects decompile byte for byte as before, and
  every stock datatest still passes.
- Seven writes stay whole: three in UsbChgPortUpdate, and
  KbdMcuSyncReg3FromHostMode's `gKbdMcuReg3Sync` and
  `gEcRam.HostFeatureFlags` around its calls. Why they do is not examined.

# The decompiler patch: a short return tail in each branch (tail-split-2)

`tail-split-2.patch` is applied after `multibit-fields-1`. It changes
`ActionReturnSplit::isSplittable` and `ActionInferTypes::apply`
(`blockaction.cc`, `coreaction.cc`), `CloneBlockOps::patchInputs`
(`funcdata_block.cc`) and adds a counter to `Funcdata` (`funcdata.hh`,
`funcdata.cc`).

## What it corrects

A compiler that saves space ends many branches with a jump to one short tail:
a store or two and the return. Stock copies such a tail into the branches only
when it holds nothing but the return, so every other branch prints as
`goto LAB_…` to it. The patch copies a tail of up to six operations into each
branch that jumps to it, a store included: the tail holds no call and no branch,
and reads only what its block computes or receives.

A tail stays shared, with its `goto`, when a local is a pointer whose type is
locked at the tail's start, where the branches join. The first version copied
it too: each copy read through its branch's own value, which has not that type,
and a function that read a field there lost its C ("PTRSUB off of non
structured pointer type", issue 38a67869, GetNextRootBridge in PciHostBridge).
A tail that only returns is copied as stock does. Not covered: a rule that
moves the locked pointer from the join to an operation both branches share
(`RulePushMulti`) leaves a join without a lock; no function that does it is
known. The cases are `tests/owner/TailCases.java`.

Each round of copies adds varnodes to type. Stock stops type propagation after
seven passes and prints `Type propagation algorithm not settling`; the patch
allows one pass more for each round of copies, at most eight.

## What depends on it

- The marker `byteripper-decompiler-patch` names it, so a module's recipe
  changes and the next publish writes a new artifact.
- The numbers below are of the first version, `tail-split-1`; the second leaves
  some tails shared, and how many is not counted yet.
- ItEcNmD562 (889159a7): `goto` from 628 to 400, functions with a `goto` from
  86 to 74. ItEcNmD711 (d9039697): 391 to 335, 85 to 77. The C grows by about
  250 and 130 lines.
- For every function of both modules the instruction graph between conditional
  branches and calls, and the calls, stores and global writes, are the same as
  stock's.
- A local whose name was given where branches joined can lose it when the join
  is copied away, because Ghidra keeps a local's name at the place the variable
  starts. With both patches, ItEcNmD562 has eight such locals in seven
  functions and ItEcNmD711 three in two named functions (and six in one
  function no review has named); they print as `bVar`/`uVar` until named again.

# The decompiler patch: a tree of compares as a switch (compare-switch-1)

`compare-switch-1.patch` is applied after `tail-split-2`. It adds
`ActionCompareSwitch` (`blockaction.cc`, `blockaction.hh`), run once after the
main loop, and `JumpTable::synthesize` (`jumptable.cc`, `jumptable.hh`); it
changes `CollapseStructure::ruleBlockSwitch` (`blockaction.cc`), the comment
placement in `CommentSorter::findPosition` (`comment.cc`), and gives
`BlockBasic` the address ranges of folded compares (`block.hh`) and `Funcdata`
the jump table it owns after flow (`funcdata.hh`).

## What it corrects

An EC compiler with no jump tables makes a `switch` into a binary search of
compares against constants. Stock prints that search as nested `if`s, and the
cases the search reaches from several places as `goto`s.

| stock | patched |
|---|---|
| `if (gEcRam.HostCmd == 0x10) { … } else if (gEcRam.HostCmd < 0x11) { … goto LAB_ram_00013e5c; …` | `switch(gEcRam.HostCmd) { case VpcCmd_R_Vpc1_10: … case VpcCmd_R_BlMax_11: … }` |

A tree is folded when every compare in it tests one value of at most two bytes,
or that value moved by a constant, against constants; when it has three compares
or more and four cases or more; when at most one case takes more than sixteen
values (the `default`); and when a case reached from several compares gets the
same data along each of them. A value computed in any other way — a mask, a
shift — is itself the switch variable (`switch(x & 0xF)`). The value set of
each case comes from evaluating the compares for every value of the variable.

A case that is a short return other code also reaches gets its own copy, and a
switch waits for a case that still branches to collapse before it collapses
itself; otherwise both come out as `goto`s.

A comment on a folded compare prints at the top of the case that compare picks
out, or after the switch's own block when it picks out none. What only the
compares computed is removed with them, and a join a case is left with one way
into becomes a plain copy.

The table is the decompiler's own: it is never sent to Ghidra with the
function, so Ghidra's switch analysis does not take the compares for a computed
jump and rewrite their references.

## What depends on it

- The marker names it after `tail-split-2`.
- ItEcNmD562: `goto` from 400 to 361 (628 stock), switches from 2 to 96;
  AcpiEc_RunEcRamCommand from 29 `goto`s to 0, ChgPdcPort0AlertStep 24 to 1,
  ChgPdcPort1AlertStep 23 to 1, ChgUcsiControlWrite 32 to 7. ItEcNmD711: 335 to
  325 (391 stock), switches from 26 to 84. The C stays the same length.
- Each of the 156 folded trees of the two modules was checked against Ghidra's
  emulator running the original instructions, every value of the variable
  (all 256 for a byte): 155 agree on every value, one could not be emulated.
  Functions with no fold have the same instruction graph and effects as with
  `tail-split-1` alone.
- What remains are mostly cases that share code with a call in it, which is not
  copied, and a few functions where the new structure trades one `goto` for
  another (SmbMailboxRunSelectable, GpioDebounceInput: +2 each).
- Case labels print as numbers where the switch variable has no enum type,
  though the compares had names for the constants.
- x86 modules change too, so their recipe changes as well. On five x64 and IA32
  modules (PeiVariable, PeiCore, AmdSocFp6CznPei, AmdPspSmmV2, BdsDxe) both
  patches together take `goto` from 606 to 566 and add 26 switches;
  GetBootDevicePathType in BdsDxe becomes three nested switches with no
  `goto`. RegisterNetworkBootOptions gains three `goto`s and UnescapeWideString
  one, where a range compare inside an `&&` joins the tree. The 28 folds were
  read against stock's C, and the emulator agrees on every value for those it
  could place.
- Every stock datatest passes as before, and the unit tests fail the same 23 as
  without the patch.

# The NDS32 language patch: standby

`nds32-standby-1.patch` changes one constructor of Ghidra 12.2's
`Ghidra/Processors/NDS32/data/languages/nds32.sinc`. The script compiles
`nds32le.sla` and `nds32be.sla` with it, beside the x86 ones.

## What it corrects

`STANDBY` stops the core until an interrupt or a wake-up event, then goes on
with the next instruction. Stock models it as `goto inst_start`, a branch to
itself, so the flow ends at it: the code after it is never disassembled, the
function around it ends there and decompiles as `do {} while (true)`, and a
caller can be cut after the call. In ItEcNmD562 the function at 0x20CD2 lost
its return at 0x20CE6 (issue a29c3b91).

| instruction | stock | patched |
|---|---|---|
| `standby n` | `goto inst_start` | `standby(n:1)`, falls through |

The instruction text, bytes and lengths do not change.

## What depends on it

- The marker `byteripper-language-patch` names both language patches with
  their processors on its first line,
  `x86:descriptor-tables-1+NDS32:nds32-standby-1`, and hashes the four
  compiled files. A module takes only its own processor's: `language_patch`
  in the owner's `hello` and in the artifact is `nds32-standby-1` for an EC
  module and `descriptor-tables-1` for a UEFI one, so an x86 recipe id stays
  `-lang-descriptor-tables-1` and an EC one reads `-lang-nds32-standby-1`.
  A patch written without a processor is NDS32's when named `nds32-…`, else
  x86's (`LanguagePatches`).
- The language id and version stay as they are. A project made before opens
  on the patched Ghidra and reads its standby sites as falling through at
  once, but the code stock never read past them and the bodies it cut stay
  as they were: `ghidra_ec_reapply` disassembles that code and gives the
  functions their bodies, only on a Ghidra with this patch.
- A project's environment names its processor's language patches; an
  install with a patch the project was made without opens it, one without a
  patch the project was made with does not.
- At a new Ghidra version the script stops, because `nds32.sinc` is another
  file: read the patch against it, then make a new patch and a new id.

# The NDS32 language patch: bmski33 (nds32-bmski33-1)

`nds32-bmski33-1.patch` changes one constructor of the same `nds32.sinc`, on top of
`nds32-standby-1`. The script compiles both into `nds32le.sla` and
`nds32be.sla`.

## What it corrects

`BMSKI33 Rt3, imm3u` keeps one bit of a register in its place:
`Rt3 = Rt3 & (1 << imm3u)`, as the AndeStar V3 manual gives it. Stock shifts
the bit down to bit 0, `(Rt3 >> imm3u) & 1`. Both agree where the result is
tested against zero, which is most uses, so stock reads right there. Where the
result is stored they differ: in ItEcNmD562 at 0x1B0FA, `bmski33 a0,7` and a
store reset the state counter in bits 0–5 of RAM 0x81008 and keep the flag in
bit 7, as the `andi 0xc0` beside it does with bits 6 and 7; stock read it as
writing 0 or 1. Upstream pull request 9679 makes the same change.

| instruction | stock | patched |
|---|---|---|
| `bmski33 rt3, n` | `rt3 = (rt3 >> n) & 1` | `rt3 = rt3 & (1 << n)` |

The instruction text, bytes, lengths and flow do not change.

## What depends on it

- The marker names it with its processor,
  `x86:descriptor-tables-1+NDS32:nds32-standby-1+NDS32:nds32-bmski33-1`, and an EC
  recipe reads `-lang-nds32-standby-1+nds32-bmski33-1`. Its name starts
  `nds32-` because a project's record keeps its patches without the
  processor, and reads such a name as NDS32's.
- The language id and version stay as they are. A project made before opens
  on the patched Ghidra and takes the new p-code at once: the flow is the
  same, so nothing is disassembled again, and a publish brings the C across.
- Where a register is read for its bits, the decompiler merges the reads
  differently, so a local the review named can come back as `bVar1` or
  `GVar1`; it is named again before the next publish. On ItEcNmD562 that is
  26 functions, five of them with a name that goes.
- At a new Ghidra version the script stops at `nds32.sinc`, as for
  `nds32-standby-1`.

# The NDS32 language patch: push25 (nds32-push25-1)

`nds32-push25-1.patch` changes `push25` in the same `nds32.sinc`, on top of
`nds32-bmski33-1`.

## What it corrects

`PUSH25 Re, imm` with Re of 1 to 3 also sets `s2` (R8) to its own address with
the two low bits clear, as the AndeStar V3 manual gives it. Stock does it behind
a branch inside the instruction, `if (re2 < 1) goto <end>`, and from the `pc`
register, which nothing in the language writes. The branch is on a constant, but
it ends the block: where a compiler puts `push25` between a switch's bound check
and its table, the decompiler does not see the check, reads the table without an
end and fails with "Bad instruction count exceeded", or prints a jump through a
pointer. The patch sets `s2` where Re is already known, with no branch, from the
instruction's address.

In ItEcNmF701 the functions at 0x19284, 0x194E4, 0x1A590, 0x1A664 and 0x1C374
come out as switches of 11, 11, 5, 5 and 7 cases; stock gives none of them. One
without a `push25` before its table (0x18144) reads the same in both.

## What depends on it

- The marker names it as the other two, `+NDS32:nds32-push25-1`.
- The language id and version stay as they are, and the text, bytes and lengths
  of the instructions too. A project made before takes the new p-code at once,
  but the cases of a switch join a function's body only when it is asked:
  `ghidra_ec_reapply` for the module, `ghidra_function_create` for one function
  (TOOL_CONTRACTS §18 W8).
- A load through `s2` (`lwi45.fe`) reads from a known address now.

# The decompiler patch: pieces of a wide bit-field structure (flat-bitfields-1)

`flat-bitfields-1.patch` is applied after `compare-switch-1`. It changes
`RuleBitFieldOut::applyOp`, `BitFieldInsertTransform::joinedStorage` and
`checkOriginalBase` (`bitfield.cc`, `bitfield.hh`) and
`RuleSplitMergedStore::isBitfieldGlobal` (`ruleaction.cc`), and adds the
datatest `flatbitfield.xml`.

## What it corrects

A global typed as one flat structure of bit fields wider than a byte is written
a byte or a halfword at a time. In straight code stock prints the field; in a
branch, or by a store that branches share, it prints the piece.

| before | after |
|---|---|
| `gChgPdcConnFlags._1_1_ = gChgPdcConnFlags._1_1_ & 0xfd;` | `gChgPdcConnFlags.DataHostA = 0;` |
| `gChgPdcConnFlags._2_2_ = gChgPdcConnFlags._2_2_ & 0xe3ff \| 0x1000;` | `gChgPdcConnFlags.PartnerFlagsB = 4;` |
| `bVar5 = gChgPdcConnFlags._0_1_ \| 0x80; … gChgPdcConnFlags._0_1_ = bVar5;` | `gChgPdcConnFlags.PowerSourceA = 1;` |

- A value that reaches the storage only through a join takes the bit fields
  from the join's storage: the type of a part of a structure is not propagated
  back to the value.
- The join may be copied into the storage instead of being the storage, when
  the copy is its only use and nothing between them calls or touches the
  storage.
- The value the fields are written into may be a join of its own, when every
  input is what the storage holds at the end of its path and nothing calls or
  writes the storage before the final write.
- A shared store is also split for a byte of a wider structure that only bit
  fields cover.

A write of part of a field, and one whose old value was read before a call,
stay whole.

## What it leaves

- Reads of a piece into a local (`uVar1 = gChgPdcConnFlags._2_2_`), and a store
  whose value is made in a block with two exits (`bVar1 | 1` and `bVar1 | 3` in
  ChgPdcReadPowerStatus).
- Where a wider value lives across the write, a field an earlier store already
  set can print a second time with the same value (`PlugPresentA = 1` in
  ChgPdcAEventHandle: one store at 0x18FAE, the branches write byte 0 only).

## What depends on it

- The marker names it after `compare-switch-1`.
- ItEcNmE681: raw pieces from 126 to 31, 12 functions changed. ItEcNmD711: 7
  functions. ItEcNmD562: 1. PeiVariable, BdsDxe, AmdPspSmmV2, PeiCore and
  AmdSocFp6CznPei: none.

# The decompiler patch: a field tested after the branches meet (joined-reads-1)

`joined-reads-1.patch` is applied after `flat-bitfields-1`. It adds
`RuleJoinedFieldRead` (`bitfield.cc`, `bitfield.hh`), run in the cleanup before
`RuleBitFieldIn` (`coreaction.cc`), and the datatest `joinedread.xml`.

## What it corrects

Code that serves several ports picks a byte of one port's flags or another's and
tests one bit after the paths meet. The test is of a different field on each
path, so no field was named.

| before | after |
|---|---|
| `bVar1 = gChgPdcConnFlags._1_1_; … return bVar1 & 1;` | `bVar1 = gChgPdcConnFlags.PlugPresentA; … return bVar1;` |

The mask moves into every branch, the ones that read other storage included
(`DAT_ram_000809a7 & 1`). Where the result is only compared with zero, each
branch reads the field's own value, without the shift.

The rule applies when all of these hold:

- every use of the joined value is under a constant mask, and there are at most
  two of them;
- on at least one path the value is a part of a wider structure and the mask is
  exactly one of its bit fields. A structure read whole prints its field after
  the join already; a mask such as `0xfe` clears a field rather than tests one;
- every path leads only to the join.

## What depends on it

- The marker names it after `flat-bitfields-1`.
- ItEcNmE681: ChgUcsiControlWrite and ChgUcsiPortPlugPresent. ItEcNmD562,
  ItEcNmD711, PeiVariable, BdsDxe, AmdPspSmmV2, PeiCore and AmdSocFp6CznPei: none.

# The decompiler patch: the cases of a Keil C51 switch (keil-cases-1)

`keil-cases-1.patch` is applied after `joined-reads-1`. It changes
`JumpBasicOverride` in `jumptable.cc`.

Keil C51 compiles a sparse `switch` to `LCALL ?C?CCASE` (or `?C?ICASE`)
followed by a table of targets and values. The 8051 pass gives Ghidra the
targets as a jump-table override, which has no place for the values, so every
case printed the decompiler's mark for a missing label.

| before | after |
|---|---|
| `case 0xbad1abe1bad1abe1:` at every case | `case 0x20:`, `case 0x30:`, …, `default:` |

The decompiler now reads the table itself, from the bytes after the call:

- a row is a big-endian target and a value of one byte (`?C?CCASE`) or two
  (`?C?ICASE`); a row that starts with two zero bytes ends the table and holds
  the default target;
- the table is taken only when its targets are exactly the override's. Any
  other override reads as before;
- several values of one target print as several `case` lines, and the last row
  is the `default`.

## What depends on it

- The marker names it after `joined-reads-1`.
- Every function of an 8051 module with such a switch. No other processor: the
  byte at the switch has to be an `LCALL` with such a table behind it.
