# Cleaning an ME region — returning an initialized CSME to its factory state

A used dump carries the state its platform wrote into the ME region. That state
is bound to the PCH it was written by, so a region moved to a board with another
PCH has to be brought back to the state the factory flashed. The usual way takes
a stock ME region of the same version and rebuilds the image with Intel's Flash
Image Tool (FIT, MFIT). This document describes how the same result is computed
from the dump alone, for which versions, on what evidence, and when it cannot be
done.

Evidence: two collections of dumps, vendor images and archives (26
December 2026), in which 436 different clean images (without 20) and 283 used dumps of CSME
11–20 have a readable volume. Everything stated as a fact below
was read from those images. What was taken from a publication or is an inference
is marked.

## 1. What each version gets

"Factory images" is the round trip of §5: how many different clean images come
back after being soiled. "Pairs" are used dumps with a clean image of the same
OEM configuration. "Used dumps" is how many of those at hand can be cleaned.

| Version | Verdict | Factory images returned | Pairs, data areas identical | Used dumps cleaned |
|---|---|---|---|---|
| ME 1–10, TXE | not supported | | | another file system (`EFFS`) |
| CSME 11 | when file 7 is present and file 6 is the manifest's | 97 of 105, 6 more with the same files | 3 of 3 | 9 of 64 |
| CSME 12 | the same condition | 33 of 46, 11 more with the same files | 2 of 2 | 16 of 36 |
| CSME 13 | the same condition; **no pair** | 10 of 11, 1 more with the same files | none | 11 of 16 |
| CSME 14 | the same condition | 45 of 61, 10 more with the same files | 12 of 12 | 27 of 39 |
| CSME 15 | always, when the bounds of the region are known | 69 of 74 | 15 of 15 | 42 of 44 |
| CSME 16 | the same | 117 of 122 | 14 of 16 | 52 of 60 |
| CSME 18 | the same | 12 of 13 | 1 of 1 | 19 of 20 |
| CSME 19 | the same; the one pair is **of another build** | 4 of 4 | 1 of 1 | 2 of 2 |
| CSME 20 | not supported | | none | §8 |

**No cleaned image has yet been booted on a board with another PCH.** The
argument of §2 says it should work; a bench test is what would show it.

## 2. Why it should work

1. **The binding is data, not code.** Two images of one board, one from before
   its first boot and one from after it, differ only in the areas of §3 (Legion
   5 Pro, CSME 16.0.15). The code partitions are signed and the platform does not
   change them; the OEM settings (`FITC`, `CDMD`, or files 6 and 7) stay as built.
2. **The binding cannot be converted.** The files the engine writes are protected
   with keys derived from a secret that is different in every PCH (Intel's CSME
   security paper). Another PCH cannot verify or decrypt them, and nobody outside
   the PCH can sign them again. So the files are not repaired, they are removed.
3. **Removing them is a state the engine expects.** A factory image has the same
   areas empty, and a new PCH builds its own files from the OEM settings at the
   first boot. In 19 used dumps of CSME 11–14 almost every record of file 6 has
   its file in `/home`, 75–85 % of them still with the configured content.
4. **So the test is identity with a factory image.** If the cleaned region equals,
   byte for byte, the region the factory flashes onto a board with a new PCH,
   the engine is given nothing by which to tell them apart. That is what §5 shows.

What this does not cover is what lives outside the region: the fuses of the PCH,
the RPMC counters of the flash chip, the descriptor (§6).

## 3. The areas and what is done to each

Offsets are from the partition's start unless said otherwise. CRC-16 is
CCITT (polynomial 0x1021, initial 0xFFFF).

| Area | Versions | Factory state |
|---|---|---|
| `MFS` | all | rebuilt, §4 |
| `EFS` | 15 and later | rebuilt without files, §4 |
| `IVBP`, `FLOG`, `PSVN` | where present | FF |
| `FDCR` (a second MFS volume) | some 15 and later | FF |
| `UEP`, second half (0x1000…) | 12 and later | FF |
| `UEP`, first half | 12 and later | some bits cleared, below |
| two 5-byte marks outside every partition, at `PSVN` − 0x7D and `PSVN` − 0x57 | 11 | FF |

Not touched, because clean images carry them too: `FITC`, `CDMD`, `UTOK`,
`HVMP`, `IMDP`, `RSTR`, `ELOG` and all code.

**The first half of `UEP`** is changed when the second half is written or the
platform's bits are set under a valid checksum. In every pair with the same
configuration an unwritten second half goes with a factory first half; the bits
without it are what a factory tool leaves in a board's dump (§7).

| Version | Bits cleared (offset: mask) | Checksummed part ends |
|---|---|---|
| 12, 14 | 0xC8, 0x158, 0x1E8: 03 | 0x208 |
| 13 | 0x7C, 0x15C, 0x238: 03 | 0x308 |
| 15 | 0x69, 0x14D, 0x231: 04; 0x80, 0x1AC, 0x21C: 01; 0x114, 0x200, 0x2E0: 07 | 0x308 |
| 16 | as 15, and 0x72, 0x236, 0x2F2: 10 | 0x308 |
| 18 | 0x56: 20; 0x58, 0x9C: 01 | 0x208 |
| 19 | 0x38: 40; 0x3C, 0xAA: 01 | 0x188 |

From the end of the checksummed part to 0x2000 everything becomes FF, and the
CRC-16 at +4 is computed again over 0x06 to that end. A `UEP` whose stored CRC
does not end there is another layout, and is refused.

The bits were read from the pairs and checked across all images: clear in the
clean ones, set in the used. For 13 there is no pair, so its rule rests on 8
clean images against 3 used; one more used dump (ThinkPad NM-C501, 13.30) keeps
something else at these offsets and is refused. The rule rests on the images,
not on names: what the bits mean is not certain.

**The CSME 11 marks** are present in 27 of 27 used dumps and in 0 of 23 clean
ones. Erasing partitions does not reach them.

## 4. Rebuilding the file systems

**MFS geometry.** Pages of 0x2000; of `n` pages, `n / 12` are System pages, the
last one is the Scratch page, the rest are Data pages of 122 chunks. A chunk is
64 bytes and a CRC-16 over the bytes and its index (u16). The System area holds
the volume header (tag, dictionary, platform, reserved, volume size, number of
file records) and the allocation table. The header fields are taken from the
dump's own volume.

**Page header**, 18 bytes: tag, page number, erase count 1, page number, first
chunk, CRC-8 (polynomial 0x07, initial 0x01), 0. The Scratch page has no tag but
its CRC is computed as if it had.

**System page index:** each entry is `transform(previous index) ^ index`, 14 bits
(`CRC16_14`), ended by 0x7FFF.

**CSME 15 and later:** no files; one System chunk, the volume header. On CSME 18
some volumes are 0x7D000 long, 62 pages and half a page: the half page is zero.

**CSME 11–14:** files 6 (`intel.cfg`) and 7 (`fitc.cfg`), copied from
the dump; one file inside file 7 is taken from the board, below. FIT places them
as follows, and so does the rebuild:

- CSME 11: the chunks of both files follow each other from Data chunk 0.
- CSME 12–14: the first 122 chunks of each file fill the last free Data page, the
  rest go on from Data chunk 0.
- The System page is a log: chunk 0; for each file its allocation-table chunks,
  in the order they are touched writing the chain from its tail to its head; then
  chunk 0 with the file's record.

**The sensor configuration.** Of the files in file 7 the running copy of
`/home/ish_srv/INTC_pdt` goes back in place of the built one (record 0x10002100
and low-level file 257 on CSME 13 and 14). It is not encrypted. In the used dumps
of 11–14 that still have file 7 the two differ on five: two Getac V110, two HP
ZBook Studio x360 G5, one Surface Pro 7. The two Getac boards of one model differ from
each other as well, so it is probably a calibration; that is an inference. The
evidence that the factory tool keeps it is one build: a V110 image rebuilt with
FIT 12.0.85 from the board's dump holds the running copy. It is carried only when
its first 8 bytes and its length are the built one's. On the ZBook they are not,
and the built copy stays: what FIT does then is not known. (At hand the rule acts on
the two V110 only: the ZBook and Surface dumps are refused for their file 6, §6.)

That build also took the running `/home/mca/eom` (1 for the built 0) and wrote
"no" into the unset `FdvEnabled` of `UEP`. The cleaning does neither. The rest of
its `MFS` differs from the cleaned dump by checksums only, and the data partitions
other than `MFS` and `UEP` are identical. Cleaned without this rule, the two Getac
boards gave the same ME region, byte for byte.

Older FIT versions lay the same files out differently: 28 of the clean 11–14
volumes. In all of them the header, the set of files and the content of files 6
and 7 are the same as in the rebuilt volume.

**EFS:** pages of 0x1000: System page, Scratch page, Data pages. The System page
keeps its dictionary, page counts and table revision; its revision becomes 1 and
its index the identity. Each file's place in the Data pages is kept as an empty
slot: size FFFF and the page's marker, a CRC-16 of the page number. The places
come from the table for the volume's platform, dictionary and revision
(`FileTable.dat`, `EFST`); only places the dump itself has are kept, because the
set depends on the ME version that first created the volume. For 18 and later the
places come from Intel's own tables in MFIT 18–21, which lack nine that every
factory image has; those, and three a used 18 volume may have lost, are always
written (`EFSBuilder.factorySlots`). Checksums are CRC-32
with initial value 0 and no final inversion.

## 5. The evidence

Two independent checks, both of the shipped code. Taken on
2026-12-26. The pairs, and what is written into every dump at hand, are the same
as with commit badc4ece, but for the refusals of §6 and the `UEP` bits below.

**The round trip.** Four bytes are written into `FLOG` of a clean image, so that
it counts as used, and the image is cleaned. The result has to be the original.
This shows that the rebuilt `MFS` and `EFS` are what the factory tools write.
Of 436 different images 387 came back byte for byte over the whole file. The
other 49:

| Images | What differs |
|---|---|
| 28 | CSME 11–14: another layout of the same files (§4) |
| 7 | CSME 11, 12, 14: no file 7, refused |
| 3 | CSME 15, 16: the "clean" image had entries in `FLOG` |
| 8 | CSME 14, 15, 16: a board's `UEP` bits had been left in the "clean" image and are cleared (§7) |
| 1 | CSME 15: no descriptor, refused (§6) |
| 1 | CSME 14: `IVBP`, `FLOG` and `PSVN` of the "clean" image were not empty |
| 1 | CSME 18.0.0, cleaned with FIT: a board's `UEP` bits and `FDCR` were left in it |

The round trip says nothing about `UEP`, which is clean already. That is what the
pairs are for.

**The pairs.** A used dump is cleaned and compared with a clean image, mostly the
vendor's, of the same OEM configuration. In 48 of 50 the data areas are
identical. Some of the dumps are of one board model, so these are not 50
independent cases. Where both images hold the same firmware build the whole ME
region is identical, with these exceptions:

| Dump | Bytes | What they are |
|---|---|---|
| ASUS G614J, Clevo PD70SNE-G (CSME 16) | 10 in `EFS` | three empty slots the used volume does not have, and the page's checksum; it was made by an earlier version |
| MSI GE66 | 3,438 | version fields written by FIT |
| ASUS GU603ZX, FX506 | 384, 15 | manifest dates and build fields |
| MSI MS-15631 | 10 | outside the data partitions, **cause unknown** |

The CSME 18 pair (ASUS GU605CW against the vendor's image) is identical over the
whole region. The CSME 19 pair has the same settings and another build, so only
its data areas can be compared; they are identical.

Every cleaned dump reads as clean when it is cleaned again.

## 6. When it must be refused, and what it does not cure

**File 7 is missing** (CSME 11–14). It holds the OEM settings, and the engine
drops it on many boards: 54 of 64 used CSME 11 dumps, 8 of 36 CSME 12. The
settings are then partly in encrypted files only.

**File 6 is not the firmware's** (CSME 11–14). The signed manifest holds its
SHA-256. A field update of the ME replaces the code and leaves the old file: 6
of 40 CSME 11 dumps (those on the local disks), 12 of 36 CSME 12 dumps, 4 of 16
CSME 13, 9 of 39 CSME 14. Whether the engine would refuse it was not tested. The
right file 6 is only in a stock region of that version.
Only the manifest of `FTPR` inside the ME region counts: in 5 of those CSME 11 dumps only the MFS
holds the digest of the old file 6. Outside the MFS it was found nowhere but in
the manifest of `FTPR` (223 images).

The app carries a catalogue of the right files, `IntelConfigurations.bin`
(`Packages/MEFirmware`, `Data/IntelConfigurations.swift`), found by the digest in
that manifest. It is static: versions from after the stock regions' archive
(June 2022) are in it only as far as dumps brought them. To add images, of which
only those that hold their own file 6 count:

```
swift run --package-path Packages/MEFirmware MEFirmwareCLI --intel-cfg \
    Packages/MEFirmware/Sources/MEFirmware/Resources/IntelConfigurations/IntelConfigurations.bin <image>…
```

The cleaning does not use it yet: file 7 was written for the old file 6, whose
records are not all those of the new one, and has to be brought in line first.

**The partition table does not fit the region.** Nothing is written when

- the size the MFS volume declares is not the one its partition has;
- an area to be written, or a CSME 11 mark, lies outside the ME region or over
  another partition, the table or another such area;
- `EFS` is missing on 15 and later;
- `UEP` has another size or no tag;
- the bytes hold a BIOS and no descriptor says where the ME region ends.
  17 images at hand are refused for this: they have no descriptor at the start,
  and many of them are named as the chip of an HP board's embedded controller.

One overlap is no damage: 90 CSME 11 images have a `DLMP` entry of 0x3000 bytes
that starts 0x2000 before `MFS`.

After the work the bytes outside those areas are compared with the original once
more, independently of these checks.

Without file 7 or with a foreign file 6 a stock ME region of the same version and
FIT are needed. On CSME 15 and later neither arises: the defaults are in the signed code and the OEM
settings in `FITC` and `CDMD`.

**Not cured by cleaning:**

- An image that does not fit the PCH: generation, SKU, stepping.
- Fuses already set in the other PCH: OEM key hash, Boot Guard profile, End of
  Manufacturing.
- An image set to close End of Manufacturing, or with a locked descriptor, does
  so on the new PCH at the first boot, and that is irreversible. Cleaning leaves
  the setting as it is; the user has to be told before saving.
- Keys of the firmware TPM (PTT) are lost: BitLocker asks for its recovery key.
- A flash chip whose RPMC counter is bound to another PCH. Not examined.

## 7. Why the donor method is still the common advice

An inference from the dumps, not a documented reason:

- It works in the cases of §6, which are most used CSME 11 dumps and
  more than half of CSME 12. A method that fails on most boards of its time does not become advice.
- Tools that clean the dump itself fill whole partitions with FF. On CSME 11–14
  that removes files 6 and 7 with the rest, and on every version it leaves the
  `UEP` bits and the CSME 11 marks.
- FIT is not a perfect reference either: MFIT-made clean images of a Lenovo LOQ and
  of a ThinkPad T14s Gen 5 kept the board's `UEP` bits, and so did eight clean
  images of CSME 14 to 16 at hand.

## 8. Versions not supported, and what is missing

**CSME 20.** Four clean images and two used dumps, no pair. The empty volume is the
one of 18 and 19. In `UEP` the checksummed part ends at 0x108, and 0x28 (40) and
0x2C (01) are seen set. Needed: a used and a factory dump of one board.

**Variants of 13 and 14.** A CSME 14 volume of platform 5 (Compal LA-J771P) and
the `UEP` of the ThinkPad NM-C501 (13.30): one image each.

**ME 7–10, TXE.** The data is in `EFFS`. A clean `EFFS` is not empty: it holds
3,000–32,000 bytes of settings, mixed with the engine's own in a used dump. `FOVD`,
`MDES`, `FCRS` and, on 9 and 10, `PSVN` change too. Needed: the `EFFS` format.

**ME 1–6.** Not examined; the few dumps at hand (6.0) have no clean counterpart.

## 9. In the app

The rules are `MERegionCleaner` in `Packages/MEFirmware`: bytes in, the bytes to
write or a reason for refusing out. The ME Analyzer offers it, says what will
change and warns of §6 before it writes, and writes it as one undo step. A
change to a rule is checked against the pairs of §5 again, with
`MEFirmwareCLI --clean`; no dump is committed.

## Sources

Used as hints and checked against the dumps:

- [Intel CSME Security White Paper](https://www.intel.com/content/dam/www/public/us/en/security-advisory/documents/intel-csme-security-white-paper.pdf)
- [D. Sklyarov, Intel ME: Flash File System Explained](https://blackhat.com/docs/eu-17/materials/eu-17-Sklyarov-Intel-ME-Flash-File-System-Explained-wp.pdf)
- [Win-Raid, cleaning dumped ME regions](https://winraid.level1techs.com/t/guide-clean-dumped-intel-me-txe-regions-with-data-initialization/31277)
- [MEAnalyzer, `FileTable.dat`](https://github.com/platomav/MEAnalyzer)
