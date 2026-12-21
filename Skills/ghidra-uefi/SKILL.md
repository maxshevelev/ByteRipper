---
name: ghidra-uefi
description: Review one PEI or DXE module of a firmware dump in Ghidra — ByteRipper or byteripper-server is the oracle for where the module is and what its bytes are, and this skill reviews it in a kept Ghidra project through the `ghidra_` tools: decompiled C, names, signatures, types, comments, a module description, published into the code store. Use when a person asks what a PEIM or DXE driver does, where a function is called from, or why a module in a dump misbehaves; when a module inside a Tiano or LZMA section has to be disassembled; or when a firmware image has to be read as code rather than as bytes. Read together with ghidra-review, the common rules.
---

# A UEFI module in Ghidra

**Read the common rules first**: `ghidra-review` (`SKILL.md` and
`reference/description.md`), what every review follows. This file holds what is
added for a UEFI module, under the same section numbers.

ByteRipper knows where a module is: it has walked the volumes, opened the FFS
files, decompressed the Tiano and LZMA sections and named the PE32 and TE
images. Ghidra knows what the module means. A review never parses firmware
volumes itself — a second parser would disagree with the panel the person sees.

| reference | what it holds |
|---|---|
| `reference/interfaces.md` | the interfaces record: what goes in it and how |
| `reference/uefi-images.md` | the structures and the addresses |
| `reference/uefi-pass.md` | what `ApplyUefi.java` names and types before a review |

The scripts here (`owner/`, `scripts/ApplyUefi.java`, `ExportCode.java`,
`cas_cli.py`) are run by the server. A review never runs them by hand.

## 1. Find the module

`uefi_find` with `guid`, `name` or `type: "Section"` (`PE32 image`,
`TE image`) gives the node id, the path, and `in_compressed`.
`uefi_tree` / `uefi_node` give size, types and place. A name there is the
firmware's, not the review's. Never guess offsets:
`uefi_node_data` reads a node even when it has no file address.

- **F2.** Read the PEI APRIORI order from the APRIORI file's Raw section with `uefi_node_data` (`part: "body"`), as 16-byte GUIDs in dispatch order. A description states it only as a condition.
  Why: the file usually sits in a compressed section `read` cannot reach, and the order is a fact of the image, not of the module.
- **F3.** Never decode a GUID from hex by hand. Take its string from a tool answer — `ghidra_set_data` with type `EFI_GUID` (a wrong or probe name is refused with the GUID and the registry's name), `find_bytes`, `uefi_node` — and run `ghidra_guid_add` with `dry_run` first. Take its bytes from `ghidra_interfaces`, `ghidra_bytes` or the registry, never from a printed C constant or the Code tab: it may show Data4 as a single little-endian number.
  Why: Data4 is a byte array and is never swapped. A hand-decoded GUID reached the shared registry, which only an administrator can clean.

## 2. Open

The server converts a TE image as `ghidra_create` sends it. Tools only a UEFI
review uses: `ghidra_interfaces`, `ghidra_set_interfaces`, `ghidra_guid_add`,
`guid_registry`, and `ghidra_code_mode` for 16- or 32-bit code.

## 3. What a review makes of the code

**Rule 1: names.** `EFI_STATUS`, DEBUG levels, POST and halt codes and vendor
group/type ids are enums. A port, an MSR and a PCI address get
`ghidra_equate`, and each port write its `eol` comment.
A GUID takes the GUID registry's name (`guid_registry`), in EDK2's form, for
its label, the interfaces record and comments alike; one the registry lacks
is added with `ghidra_guid_add` where the code shows its role, as a
placeholder (`gUnknownPpi9C98130AGuid`) when the role has no name. A name the
registry refuses is the registry's to keep.

- **N1.** Before naming a GUID anywhere, look it up in the GUID registry, or grep the tag's `.dec` files with leading zeros stripped from each field (`1f34d25`).
  Why: names from memory were wrong, and a grep for the padded form called an EDK2 GUID vendor-added.
- **N2.** A depex GUID missing from the module's own INF is "added by a linked library"; name the library only when established.
  Why: PcdLib and friends add depex entries the INF never lists.
- **N7.** Decode a 4-character table tag pushed as a dword low byte first: 0x30334124 is "$A30".
  Why: three modules had their tags reversed.
- **N10.** A placeholder GUID name (`gUnknownProtocol…Guid`) gets its real name from the module's own string that names the interface (a DEBUG "… INIT COMPLETE" or a protocol name), offered as an addition with `ghidra_guid_add`; never invent one from the role alone.
  Why: the module's bytes are evidence; a role is not a name.

**Rule 2: structures.** The server's patched language prints `SIDT` as
`InterruptDescriptorTableLimit()` / `…Base()`; name the temporary and type
the stack slot `IA32_DESCRIPTOR`.

- **S1.** In an IA32 PEIM, type the local holding `InterruptDescriptorTableBase()` as `EFI_PEI_SERVICES ***` first, then read the C back; check the entry point too.
  Why: one retype turns every `*(code **)(*(int *)(IdtBase - 4) + 0x34)` into a named service.
- **S7.** Map a PPI or protocol table from its descriptor: type the descriptors, take the base from the `Ppi` field, count slots by the type the module builds, check the next datum starts where the table ends, match each slot to its body.
  Why: tables sit back to back; a table read from the wrong base invented contradictions.
- **S8.** Before writing what a PPI or protocol call means, match the GUID at the locate to its header and the call's offset to that member. A file name is no evidence.
  Why: a "board check" taken from a file name stood five revisions while the code called `GetSku`.
- **S9.** Read a PCD's start value from PcdPeim's Raw section with `uefi_node_data`; an offset past the header's `Length` is uninitialised, which starts at 0.
  Why: a "cannot run" branch must rest on the value in the bytes.
- **S12.** A protocol's true size and slot count come from its installer's static interface table: read the table as u64 words with `uefi_node_data` (or `read`) at the address the install passes, and type the protocol from that.
  Why: the callers use only some slots; the installer's table is the whole structure.
- **S13.** A registry function whose layout depends on the EDK2 version takes the suffix `_STABLEyyyymm` of the first `edk2-stable` tag whose source has that layout. A shared type does not: its older layout is a revision under the library's name (TOOL_CONTRACTS §16.1 L6), named by that same tag (`revision: "edk2-stable202005"`). Find it from the per-file history (`gh api repos/tianocore/edk2/commits?path=…`, then `…/compare/<commit>...<tag>`).
  Why: a tag is a point anyone can open; a year is four releases.

**Rule 3: names that stay.** The convention is EDK2's `CamelCase`.

**Rules 5 and 6.**

- **K9.** Name a status from its value decoded against `Base.h` and the `return` lines, not the `@retval` comment.
  Why: an EDK2 comment says INVALID_PARAMETER where the code returns UNSUPPORTED.

**Rule 8: its interfaces are recorded.** Every install, locate and notify of a
PPI or protocol goes into `ghidra_set_interfaces` with its registry name,
address, condition and purpose (`reference/interfaces.md`). Each of the three
lists is answered, empty when the module does none.

- **I1.** Write a record entry's purpose without naming a single installing module; call a GUID "vendor" only when no EDK2 `.dec` holds it.
  Why: which module installs a GUID is a fact of the image, not of these bytes.
- **I2.** Record `address` as the service CALL instruction, never the PUSH or MOV before it.
  Why: the address lands a reader on the call.
- **I3.** Read the FFS file's dependency section before writing interfaces and Known problems; a failed locate of a PPI the depex requires cannot occur.
  Why: a review listed a crash for a missing PPI the depex guarantees.
- **I4.** `ghidra_set_interfaces` takes kinds `ppi` and `protocol` only; configuration tables and event groups go into the description.
  Why: other kinds are refused.

## 4. What a finished function looks like

The signature reads in EDK2 terms:

```c
/* Reads and validates the DOS and PE headers of an image ... (plate: steps,
   ImageError values, header offsets, what the union prints through a sibling) */
EFI_STATUS PeCoffLoaderGetPeHeader (PE_COFF_LOADER_IMAGE_CONTEXT *ImageContext,
                                    EFI_IMAGE_OPTIONAL_HEADER_UNION *PeHeader)
{
  EFI_IMAGE_DOS_HEADER DosHeader;
  /* Step 1: the DOS header. ReadSize is in/out — a shorter answer means the
     file ends before the header does. */
  Status = (*ImageContext->ImageRead) (ImageContext->Handle, 0, &ReadSize, &DosHeader);
  ...
```

## 5. Library functions

Kinds are `edk2`, `amd` (AGESA), `intel` (FSP/RC). Port and MMIO access and
HOB, PPI and PCD lookup are general services too. The evidence of a kind is the
EDK2 routine's body; an AGESA assert code or argument convention, or the same
bytes in another AMD module; Intel's open packages, or the same bytes in an FSP
module.

An EDK2 function takes its text from the source at `edk2-stable202608`
(`~/Projects/edk2-stable202608`): its prototype, its locals' names, its doc
comment in the plate's words plus what this build does differently, ending in
`Evidence: <Function>, <path>:<line>` (the line of the definition's name).

- **L3.** Name a variant of an EDK2 routine by the EDK2 name plus a suffix for the difference (`AllocatePool_RegArg`).
  Why: an invented base name cannot be grepped or cited.
- **L7.** Verify an `Evidence:` line in the tag tree: the file, the function, and the logic described.
  Why: 12 of 69 plates written from memory named the wrong library; the publish checks only the line.

## 7. The code store

`code_query` also reads a UEFI module's POST codes.

## 8. What the decompiler gets wrong

The loaded base is the header's ImageBase (a compressed module usually has 0,
so its addresses are offsets). x64 UEFI uses the Microsoft convention. The
UEFI pass names what EDK2 can name and no more; vendor functions arrive as
`FUN_` until a review names them.

- **W3.** On x64, read a variadic call's arguments from the stores before the `CALL`; fix a known callee's signature or say the decompiler lost them.
  Why: Ghidra drops arguments five and later when it does not know the arity.
- **W6.** Read the instructions for `MOV reg,imm; CALL reg` before calling a plate's "calls X" false.
  Why: such calls are missing from `ghidra_xrefs` and the store's callees.
