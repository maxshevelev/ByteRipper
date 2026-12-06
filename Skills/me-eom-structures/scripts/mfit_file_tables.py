"""Emit the EFS file tables a Modular Flash Image Tool carries, as map sources.

An EFS volume's Data pages are one flat byte area with no directory in them:
where each file starts, how much room it has and what it is called is the
`EFST` table, and whether a file ends with an Integrity table is the `FTBL`
row beside it. Upstream MEAnalyzer keeps both in `FileTable.dat`, keyed by the
MFS volume's FTBL platform; from CSME 18 on that file has no row for the
platform the volumes name (0x12), and the platform byte no longer tells the
generations apart — CSME 18 and CSME 20 both write 0x12 and lay their volumes
out differently.

The tool itself carries the tables. Each `mfit.exe` holds one zlib-packed blob
that opens with `FTBL` — the same blob upstream's `-mfs_ftbl` option parses
(`MEA.py` 11290): an `FTBL` header and one file table per dictionary, then at
`HeaderSize` an `EFST` header and one EFS table per dictionary. This script
finds that blob, reads the EFS tables, joins each EFS file to the `FTBL` row
that claims it (the row whose VFS ID is the file's, the lowest File ID first,
as `FileTable.records(namingFileIndices:)` picks it), and writes one map
source per tool:

    python3 mfit_file_tables.py <out-dir> mfit-18.exe mfit-18.1.exe …

    # then compile (Skills/me-eom-structures/SKILL.md, "EFS file tables")
    python3 map_bin.py build --out … --manifest … filetable/*.json

The tool's version is its PE file version (`VS_FIXEDFILEINFO`), which is how
the engine picks the table nearest the firmware it reads.

Stdlib only, read-only, no network; read the diff, don't paste blind.
"""

import json
import os
import re
import struct
import sys
import zlib

FTBL_ENTRY = 0x44
EFST_TABLE = 0x28
EFST_ENTRY = 0x3C
EFS_PAGE_DATA = 0x1000 - 0x10 - 0x08   # a Data page's bytes between header and footer


def tool_version(blob):
    """The PE file version, from `VS_FIXEDFILEINFO` (signature 0xFEEF04BD)."""
    at = blob.find(struct.pack("<I", 0xFEEF04BD))
    if at < 0:
        raise ValueError("no VS_FIXEDFILEINFO")
    high, low = struct.unpack_from("<II", blob, at + 8)
    return [high >> 16, high & 0xFFFF, low >> 16, low & 0xFFFF]


def ftbl_blob(blob):
    """The one zlib stream that inflates to an `FTBL` blob."""
    found = []
    for match in re.finditer(rb"\x78[\x01\x5e\x9c\xda]", blob):
        try:
            out = zlib.decompressobj().decompress(blob[match.start():match.start() + 4_000_000])
        except zlib.error:
            continue
        if out[:8] == b"FTBL\x00\x00\x00\x00" and out not in found:
            found.append(out)
    if len(found) != 1:
        raise ValueError("expected one FTBL blob, found %d" % len(found))
    return found[0]


def text(raw):
    return raw.split(b"\x00", 1)[0].decode("utf-8").strip()


def ftbl_tables(data):
    """Dictionary → [(fileID, row)] in the blob's order."""
    _, _, _, count = struct.unpack_from("<4sIII", data, 0)
    tables = {}
    for index in range(count):
        dictionary, offset, entries, _ = struct.unpack_from("<IIII", data, 0x10 + index * 0x10)
        rows = []
        for entry in range(entries):
            at = offset + entry * FTBL_ENTRY
            path = text(data[at:at + 0x30])
            file_id, access, group, user, vfs, unknown = struct.unpack_from(
                "<IHHHHQ", data, at + 0x30)
            rows.append({
                "fileID": file_id, "path": path, "access": access,
                "group": group, "user": user, "vfs": vfs,
                # Upstream reads the low 32 bits (`FTBL_Entry_GetUnknown`).
                "unknown": unknown & 0xFFFFFFFF,
            })
        tables[dictionary] = rows
    return tables


def efst_tables(data):
    """[(dictionary, table fields, [entries])] in the blob's order."""
    header_size = struct.unpack_from("<I", data, 8)[0]
    if data[header_size:header_size + 4] != b"EFST":
        raise ValueError("no EFST header at 0x%X" % header_size)
    count = struct.unpack_from("<I", data, header_size + 12)[0]
    tables = []
    for index in range(count):
        (dictionary, offset, entries, _, _, committed, reserved, maximum, _,
         revision) = struct.unpack_from("<10I", data, header_size + 0x10 + index * EFST_TABLE)
        files = []
        for entry in range(entries):
            at = offset + entry * EFST_ENTRY
            vfs = struct.unpack_from("<H", data, at)[0]
            name = text(data[at + 2:at + 0x32])
            if name.startswith("EFS_FILE_"):
                name = name[9:]
            page, page_offset, size = struct.unpack_from("<HHH", data, at + 0x32)
            efst_reserved = struct.unpack_from("<I", data, at + 0x38)[0]
            files.append({"vfs": vfs, "name": name, "page": page,
                          "offset": page_offset, "size": size,
                          "reserved": efst_reserved})
        tables.append((dictionary, {"revision": revision, "committed": committed,
                                    "reserved": reserved, "maxFiles": maximum}, files))
    return tables


def map_source(path):
    with open(path, "rb") as handle:
        blob = handle.read()
    version = tool_version(blob)
    data = ftbl_blob(blob)
    rows = ftbl_tables(data)
    label = ".".join(str(part) for part in version)
    maps = []
    for dictionary, table, files in efst_tables(data):
        claims = {}
        for row in rows.get(dictionary, []):
            held = claims.get(row["vfs"])
            if held is None or row["fileID"] < held["fileID"]:
                claims[row["vfs"]] = row
        entries = []
        for file in sorted(files, key=lambda f: (f["page"] * EFS_PAGE_DATA + f["offset"])):
            entry = dict(file)
            row = claims.get(file["vfs"])
            if row is not None:
                entry["ftbl"] = {key: row[key] for key in
                                 ("fileID", "path", "access", "group", "user", "unknown")}
            entries.append(entry)
        maps.append({
            "id": "mfit-%s-%02X" % (label, dictionary),
            "name": "Modular Flash Image Tool %s, dictionary %02X" % (label, dictionary),
            "tool": version,
            "dictionary": dictionary,
            **table,
            "files": entries,
        })
    return label, {
        "kind": "filetable",
        "schema": "byteripper.map/1",
        "tool": "Modular Flash Image Tool %s" % label,
        "source": os.path.basename(path),
        "maps": maps,
    }


def dumps(document):
    """One record per line, as the other map sources are written."""
    head = {key: value for key, value in document.items() if key != "maps"}
    lines = ["{"]
    for key, value in head.items():
        lines.append(" %s: %s," % (json.dumps(key), json.dumps(value, ensure_ascii=False)))
    lines.append(' "maps": [')
    for map_index, mapping in enumerate(document["maps"]):
        fields = {key: value for key, value in mapping.items() if key != "files"}
        opening = json.dumps(fields, ensure_ascii=False)[:-1]
        lines.append("  %s, \"files\": [" % opening)
        for file_index, entry in enumerate(mapping["files"]):
            comma = "," if file_index + 1 < len(mapping["files"]) else ""
            lines.append("   %s%s" % (json.dumps(entry, ensure_ascii=False), comma))
        comma = "," if map_index + 1 < len(document["maps"]) else ""
        lines.append("  ]}%s" % comma)
    lines.append(" ]")
    lines.append("}")
    return "\n".join(lines) + "\n"


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for path in sys.argv[2:]:
        try:
            label, document = map_source(path)
        except (OSError, ValueError) as error:
            print("%s: %s" % (path, error), file=sys.stderr)
            return 1
        target = os.path.join(out, "mfit-%s.json" % label)
        with open(target, "w", encoding="utf-8") as handle:
            handle.write(dumps(document))
        print("%s: %d EFS tables" % (target, len(document["maps"])), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
