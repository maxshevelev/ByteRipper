# Ghidra: the review tools

A module is reached one way: the `ghidra_` tools of ByteRipper's own MCP
server, relayed to `byteripper-server`. The server keeps a project per module,
holds it open through an owner (`owner/Owner.java`), and publishes every change
into the CAS; a review follows a call graph, renames and types, and reads the
decompiler as it goes.

A Ghidra window with an MCP extension of its own (GhydraMCP and the like) is
not a way in: what it changes stays in that window's program, never reaches the
CAS, and its project lock keeps the owner off the project.

## The review tools, by task

| task | tool |
|---|---|
| the modules with a project | `ghidra_modules`: one module's state with `module`, every lease with `busy: true`, a name with `search`; the list in pages, `modules` then `next` → `after` |
| open one, by node, image or SHA-256 | `ghidra_create` |
| all functions | `ghidra_functions` |
| the code between bodies the analysis never cut | `ghidra_gaps` — `verdict: body` (a data reference lands in it) to create, `tail` (nothing refers to it, the body before runs into it) to merge |
| C, parameters, locals and their storage | `ghidra_function` |
| instructions around an address | `ghidra_disassembly` (a large function in pages: `limit`, then `from` = `next`) |
| who refers to an address | `ghidra_xrefs` with `to`; `held_by` lists instructions holding it with no reference |
| what a function calls | `ghidra_xrefs` with `function`; an empty `calls` means it calls nothing |
| where every module names a type | `ghidra_type_uses` — reads each module's last published analysis |
| a shared type whose name turned out false | `ghidra_type` with `delete`, `shared` and a `reason` (types that point at each other go together: `names` lists the set), then walk `ghidra_type_uses`: modules keep their copy, new ones do not get it, and a publish cannot bring it back |
| data, strings | `ghidra_data`, `ghidra_strings` |
| a publish, dry run or done that answers `publish_running` | the same call again, with the same arguments, until it answers: the work goes on and the repeat waits for it. It is no defect, and a revision may be stored already |
| `store_unreadable` | report it with the file and module it names; nothing was written |
| rename a function, a parameter, a local | `ghidra_rename`, `ghidra_rename_variable` |
| name a branch label (`LAB_<address>` in the C) | `ghidra_label` — `ghidra_rename` would name the function around it |
| a boundary the analysis got wrong, decoded from inside an instruction | `ghidra_redecode` — from the true start; a false function Ghidra named goes with it |
| the comments of a body, to check against a re-read of the C | `ghidra_function` — `comments`, with address and kind |
| a function only a table's slot points at | `ghidra_function_create` — an address inside another function's body is refused |
| a split the analysis made: two functions that are one | `ghidra_function_merge` (body of `from` into `into`, `from` removed) |
| a function that is not one, or half of a split | `ghidra_function_delete` |
| a function whose C holds the whole body of the function its last `JMP` goes to ("Exceeded maximum restarts", broken locals) | `ghidra_flow_override` with `call_return` on the jump — a tail call; `ghidra_function_create` does it itself for the target it makes |
| a function the decompiler refuses (two symbols, one variable) | `ghidra_function_locals_reset` with `names`, the two symbols its error names — they let go and the C tried again; the answer's `locals` lists what went, to give back. Without `names` every local goes |
| a function whose C does not print (a `PTRSUB` error) | `ghidra_function` with `explain: true` — bisects the referenced data with rolled-back clears and names the datum; retype that datum to `void *` if it is the workaround |
| unpublished changes to drop | `ghidra_done` with `discard: true`, on the person's word — back to the last published revision (G2) |
| a kept project to start over | never published: `ghidra_forget` by its holder, or by anyone who may write while nobody holds it. With a published revision only an administrator, in the console (the module's (i), "Let the project go…"), others get `administrator_only`: ask the Review Manager. The project and the store's copy go to the Trash, the next open is a new analysis, and names, types and comments must be written again; the revisions stay readable |
| a slot the decompiler shows as two variables, one meaning per use | `ghidra_rename_variable` with `shared` — one neutral name for the storage, the meanings in the plate |
| a name for an I/O port, an MSR, a PCI config address | `ghidra_equate` |
| 16-bit code in a 32-bit module (the reset vector) | `ghidra_code_mode` with `bits: 16` |
| 16- or 32-bit code in an X64 module (an AP's startup, S3 resume) | `ghidra_code_mode` with `bits: 16` or `32`; `64` goes back |
| a linker's clone with arguments in other registers | `ghidra_signature` with `storage` / `return_storage` |
| a helper that leaves a register its convention says a call destroys (EDX) — the caller's C shows `extraout_EDX` | `ghidra_signature` with `unaffected: ["EDX"]`, proved from every path of the helper and its callees; the program gets `<convention>_keeps_EDX`, `ghidra_function` lists `unaffected_kept`, and the callers' C reads the register across the call. `[]` undoes it |
| a function that never returns (a reset, a halt, a wait for the watchdog) — its callers' C runs on past the call | `ghidra_signature` with `__noreturn` in the prototype or `no_return: true`, proved from the function's instructions; `false` takes it back. A caller whose body runs on past the call (`callers_running_on`) still needs `ghidra_flow_override` |
| signature, comment, datum | `ghidra_signature`, `ghidra_comment`, `ghidra_set_data` |
| read a type: program, shared archive, EDK2 | `ghidra_type_definition` |
| define a type | `ghidra_type` |
| another build of a reviewed EC firmware: which functions are the same, moved or changed | `ghidra_sibling_match` with `source`, the reviewed build |
| another board's EC firmware for the same chip: which functions and data are which | `ghidra_similar_match` with `source`, the reviewed firmware; `confirmed` / `rejected` for pairs already read |
| carry that review into the other build | `ghidra_sibling_transfer` with `source` — `dry_run: true` first; then check `changed_functions`, `conflicts` and `comments_naming_moved_addresses` |
| read a function beside its partner in the other board's firmware | `ghidra_sibling_hint` with `address` (`c: true` for the partner's C), after `ghidra_similar_match` with `pairs_file` and `current: true` |
| take the module into work, before the first write | `ghidra_take` |
| make the review visible, give the module back | `ghidra_publish`, `ghidra_done` |

### I/O ports and other constants

x86 I/O ports are not memory, so a port has no label: `OUT DX,EAX` writes to
whatever DX holds. A port gets its name as an equate on the operand that holds
the number — `ghidra_equate` at the `MOV DX,0xCF8` with `value: "0xCF8"` — and
the decompiler carries the name to the `out()` the register reaches:
`out(PCI_CONFIG_ADDRESS, 0x8000A344)`. Name the PCI config address too
(`LPC_IO_PORT_DECODE_ENABLE_CFG` for 0x8000A344), and MSR numbers
(`MSR_IA32_APIC_BASE` for 0x1B). A port the code computes — `ADD DL,4` to reach
0xCFC from 0xCF8, `INC DX` from CD6h to CD7h — is in no operand and cannot be
named: say it in the end-of-line comment. Every port write gets one: which
register, which bits, and the source of the names (a PPR, coreboot, EDK2), or
that they are not known.

`ghidra_equate` names a constant with a member its enum already has. In a UEFI
module it does not extend a shared enum: a new member, a member's comment or the
enum's description goes through `ghidra_type_propose` with the whole enum.
Otherwise the next publish brings the archive's version back and the addition is
lost; a dry run shows such an enum under `types_refresh.updated`.

A name is a member of an enum that groups it — `enum: "FCH_IO_PORT"` for the
legacy ports, `AMD_MSR` for MSR numbers, `LPC_DECODE_BITS` for a register's
bits — with a `comment` that says what it stands for and where that is known
from: `"PCI configuration address port: bit 31 enable, 23:16 bus … Source:
PCI Local Bus Specification 3.0, 3.2.2.3.2."`, or `not confirmed`. The app
shows the comment, the value and the instructions that use the name when the
reader clicks it, in the C or on the number in the listing; a name without
one shows only its value. The enum is a type of the review: it is shared at
publish (`review-types-*.gdt`, kept by the server in versions) and grows member
by member from module to module — a member another module gave a different
value refuses the publish — so in the next module `name` and `enum` alone bring the comment along,
and a name the program's enums hold needs no `enum` at all. One value has one
name in an enum (an equate shows the first name of its value): a second
meaning of the same number belongs in another enum. A name given before
without an enum moves to the member with all its uses.

A constant the decompiler builds from several operands is in none of them. A
UINT64 compared as two 32-bit halves — PiSmmCommunicationPei's
`CMP [ESP+0x4],0x534D4D53` and, after three pushes, `CMP [ESP+0x14],0x34365F33` — prints in the C as
one `0x34365f33534d4d53`, and an equate on either half never shows there.
Give the whole value instead (`value: "0x34365F33534D4D53"`, at either
instruction): the name goes on the C's constant itself, by the decompiler's
hash of it, and the answer says `in_c_only: true`. The listing shows it on no
operand; the C, and the app's reader, do.

Types are explained the same way: `ghidra_type` with `description` (what the
type is, where its layout is known from) and `comments` (a field's or an enum
member's), with the C or with `name` for a type the module holds. The reader
clicks the type or a field in the C and sees the definition with its comments.

### 16-bit code in a 32-bit module

The reset vector's code runs in real mode before the switch to protected mode,
in a module Ghidra loads as `x86:LE:32`. Ghidra decodes it as 32-bit:
instructions overlap, and the C is noise. The operand and address size are
not in the bytes but in the x86 context (`opsize`, `addrsize`): `ghidra_code_mode`
sets them for [start, end), clears the instructions there, decodes the range
again from `start` without leaving it, and fixes the bodies of the functions
it touched. `ghidra_disassembly` marks such instructions `bits: 16`. In an X64
module the context also holds `longMode`: 16 and 32 clear it, so `0x48` reads
as `DEC EAX` and not as a REX prefix, and 64 sets it again; an instruction
decoded in another size than the module's carries `bits`. Real-mode
segments are not modelled: `cs:[F490h]` names F490h, not CS × 16 + F490h —
say in a comment where an operand really points. The end of the range is
where the far jump to protected mode is; the protected-mode code after it
stays 32-bit.

A program's addresses are the ones the PE header declares (see
`uefi-images.md`, "Addresses"); every tool takes and gives them with the image
base applied.

## Importing

`analyzeHeadless <project-dir> <project-name> -import <file> -overwrite`

- **The loader is chosen by content.** A file starting `MZ` goes through the PE
  loader; a TE (`VZ`) is not recognized, which is why it is converted first.
- The PE loader picks the compiler spec from the header: an x86_64 UEFI image
  gets `x86:LE:64:default:windows`, whose Microsoft calling convention is what
  EFIAPI uses on x64. `-processor x86:LE:32:default` overrides it if a module
  needs the plain convention.
- **A rebuilt PE needs all sixteen data directories.** The loader reads entry
  14 (COM descriptor) even when `NumberOfRvaAndSizes` is 2. A short table leaves
  that entry pointing into the section table; a large value there aborts the
  import with `Invalid index: <value>`. The conversion therefore writes the full
  table, with only base-reloc and debug filled.
- Warnings about `Unusual file alignment: 0x20`, `Non-standard optional header
  size` and a skipped data directory are normal for UEFI images and do not
  affect the analysis.
- The image is mapped at `ImageBase`. A compressed module with base 0 maps at
  0; the conversion can place it at a stand-in base instead if that is easier
  to read.

## Reading a UEFI module in Ghidra

1. **Start at the entry point** (`AddressOfEntryPoint`); it is the driver's
   `_ModuleEntryPoint`. Its first call usually reaches the module's
   `Initialize…`/`DriverEntry`.
2. **DXE drivers** register protocols through
   `gBS->InstallProtocolInterface` / `InstallMultipleProtocolInterfaces`. The
   GUID is a pointer to 16 bytes in `.data`; Ghidra shows the data, not a
   protocol name. Rename the function once its protocol is known from the
   module's strings or its file GUID.
3. **PEIMs** call `PeiServices` through a pointer table; the entry signature is
   `EFI_STATUS (EFIAPI *)(EFI_PEI_FILE_HANDLE, EFI_PEI_SERVICES **)`.
   `FUN_…` taking two arguments where the second is dereferenced several times
   is usually that table.
4. **Strings** in `.data` (or `.rodata`) name the hardware: PCI vendor/device
   IDs, HII package names, `Setup` variable names. `ghidra_strings` is
   often faster than reading the decompiler.
5. **The decompiler assumes C.** UEFI uses the Microsoft ABI on x64 and cdecl
   on x86; Ghidra's PE-derived compiler spec usually gets this right. Where a
   function's parameters look swapped, check whether it is EFIAPI (MS x64) or a
   callback with a different convention.
6. **Everything is `FUN_…` until named.** Keep the names from the module's own
   debug strings where they exist; they are the best ground truth.

## The owner's Java (`owner/Owner.java`)

`GhidraHost` in the server builds this file and runs it; what phase 0 of
`Design/GHIDRA_SHARED_PLAN.md` found, for anyone writing Java that keeps Ghidra
open:

- **A script under `analyzeHeadless` cannot be a server.** It runs inside the
  launcher's transaction and cannot save (`ReadOnlyException`).
- **Run your own `main` on a plain classpath**: every `Ghidra/**/lib/*.jar`
  of the install, compiled against with `javac` and passed to `java -cp`, and
  `Application.initializeApplication(new GhidraApplicationLayout(), new
  HeadlessGhidraApplicationConfiguration())`. Through `ghidra.Ghidra` and its
  `GhidraClassLoader` a class on `-cp` is loaded by the system class loader and
  cannot see Ghidra.
- **Never `GhidraProject.openProgram` for a program you edit.** It keeps a
  standing transaction; one failed change aborts it, and the next save rolls
  back every change since the last one. Open with
  `DomainFile.getDomainObject(consumer, true, false, monitor)` and wrap each
  change in a transaction of its own.
- **A GhidraScript can run in-process** without the script manager: construct
  it, `setScriptArgs`, and `execute(new GhidraState(null, project, program,
  null, null, null), new ScriptControls(out, err, monitor))`. The owner runs
  `ExportCode` that way.
- **Analysis inside your own process** needs the script manager initialised
  (a Windows analyzer looks scripts up); keep analysis in `analyzeHeadless`.
- **`analyzeChanges(currentProgram)` at the end of a pass** that changes
  signatures settles the analysis it schedules. Without it, an export in the
  same run reads the program before stack frames and parameter ids are
  updated, and a kept project — saved after them — exports differently.
- **Ghidra's call graph is a set.** `getCalledFunctions` and
  `getCallingFunctions` iterate in no fixed order; sort them before writing, or
  the same program exports different bytes.
- **`CParserUtils.parseSignature` and a name already in the program.**
  `VOID *Name(…)` with `Name` already a symbol came back as a function named
  `*Name` returning `void` — and Ghidra accepts `*Name` as a symbol. The owner
  parses under a name nothing has and sets the real one after
  `ApplyFunctionSignatureCmd`, which renames only a function Ghidra named.
- **EDK2's `VOID`, `CONST`, `IN`, `OUT`, `OPTIONAL`, `EFIAPI` are macros**, not
  types; no archive has them. Expand them before handing EDK2-spelled C to
  Ghidra's parser.
- **A function type with no convention is the program's default**, and the
  32-bit windows spec's default is `__stdcall`: every indirect call through it
  takes its arguments off the stack, so the caller's own `ADD ESP` makes the
  decompiler's stack depth wrong after each call and one stack slot prints as
  several locals. EFIAPI is `__cdecl` on IA32; the archives from revision 3 and
  every 32-bit program's function types say so (issue 4a9a4484).
- **A local's name is bound to its storage, not to its value.** Anything that
  lays a frame out again — the convention above, a callee's prototype, a
  type's size — leaves the name on the old slot, or on none, while the value
  moved; register and `HASH` names drop too. The first use, an instruction
  address, does not move: after such a change, list the locals again and
  find each name's local by its first use.
- **A type the program does not hold yet** is not found by `DataTypeParser`
  even when the EDK2 archive has it; resolve it from the archive first.
- **An anonymous `typedef enum { … } NAME;` is named by where it starts.**
  Two such enums, each first in its own `CParser.parse`, become one type of
  the program: adding `EFI_DEBUG_LEVEL` replaced the values of
  `EFI_STATUS_VALUE`, and `0x80000003` decompiled as
  `DEBUG_ERROR|DEBUG_WARN|DEBUG_INIT`. The owner writes the tag `_NAME` into
  every anonymous struct, union and enum before parsing.
- **A decompiler temporary's `unique:` storage is not stable** between two
  decompilations until it is named (then it is `HASH:…`): name a local from
  the listing you just read.
- **The project lock is exclusive and survives nothing.** A second process
  gets `LockException` while the first runs; after `kill -9` the stale lock
  does not stop the next open, and only what was saved is there.

## Pitfalls

The pitfalls reviews have met with names, types and the decompiler are kept as rules in `SKILL.md` (V, S and W, under "in practice" and "What the decompiler gets wrong") and in the `SKILL.md` of the module's kind.

- **A converted TE keeps its RVAs.** The section data is at the offsets the TE
  table gives; the conversion restores the header size, not the section
  layout. Do not "fix" a section pointer because the headers grew — the delta
  is applied to every pointer by the conversion.
- **A module inside a compressed section has no file address.**
  `uefi_node_data` reads the decompressed buffer; there is no file offset to
  look at. Do not try to find the same bytes in the file — they are not there.
- **Image base 0 is not an error.** It means the module is relocated at load
  time; the analysis is still correct relative to the image.
- **Large modules produce large JSON.** 100 KiB of x86 can be tens of MB of
  decompiled C. Read only the functions that matter with `ghidra_function`.
- **Ghidra has no TE loader** — 12.2 neither (checked in its `Base.jar`).
  Until one comes, the conversion is part of the path, not a workaround for
  one version.
- **A jump to another function's entry can print that function's body as this
  one's.** `AttemptLoadOption` at 0xA0BC in BdsDxe is a 0x36-byte dispatcher:
  it refuses a bad option at 0xA0E7, then `JZ 0x8804` at 0xA0DC and `JMP 0x8EEC`
  at 0xA0E2. Its C prints the whole body of 0x8804 in place of the branch, and
  the jump to 0x8EEC as a call that returns. A review of that C gives the stub
  the behaviour of 0x8804 and never sees the choice between the two. When a
  short function's C is longer than its instructions could produce, read
  `ghidra_disassembly`, and put the real flow in the plate.
- **An unexplained rename or conflict change is a build change until proven
  otherwise.** A live-versus-store line names the owner's `build`, the integer
  `ghidra_create`'s `hello` answers; if one does not, ask for it. `build` is when
  the owner's jar was built, so it moves when the owner's code does, and it
  says nothing of what the code is. The server replaces an owner of another
  build on the next call: the program is saved and the module reopens, and the
  new code then acts on it. A type member that changes name with no call behind
  it, or a conflict list that grows between a dry run and its publish, is
  checked against `build` before it is blamed on a write.
