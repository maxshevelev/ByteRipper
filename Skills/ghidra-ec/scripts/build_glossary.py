#!/usr/bin/env python3
"""Build the IT83xx glossary the EC pass writes into register notes.

    python3 build_glossary.py <EC-glossary.json> <reference-dir>

Reads the EC reviews' glossary (a JSON object: term -> {full, plain, source,
confidence, kind}, a register family listing its names per board under
`registers`) and writes `it83xx-glossary.tsv` beside the register map, with
the columns `kind name full plain confidence source`:

- `block`: one line per block the register map names (column 4 of
  `it83xx-registers.tsv`) that the glossary explains. A glossary term written
  `A/B` explains both names.
- `register`: one line per register name of the map that a glossary register
  entry covers, by its own key or by a name it lists for any board.

An entry with confidence `inference` says so in `full` (`(inference)` is
added where the glossary left it out). The expansions come from related ITE
chips, never from an IT8227E datasheet; the note the pass writes keeps the
map's own `not verified for IT8227E`.
"""
import json
import sys
from pathlib import Path


def clean(text):
    return " ".join(str(text).split())


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    glossary = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    reference = Path(sys.argv[2])
    lines = [line.rstrip("\n").split("\t")
             for line in (reference / "it83xx-registers.tsv").read_text(encoding="utf-8").splitlines()
             if line and not line.startswith("#")]
    rows = lines[1:]
    blocks = sorted({row[3] for row in rows if len(row) > 3})
    names = {row[0] for row in rows}

    def entry(value):
        full = clean(value["full"])
        if value.get("confidence") == "inference" and "(inference)" not in full:
            full += " (inference)"
        return [full, clean(value.get("plain", "")), value.get("confidence", ""), clean(value.get("source", ""))]

    out = []
    explained = {}
    for key, value in glossary.items():
        if value.get("kind") == "block":
            for name in key.split("/"):
                explained.setdefault(name.strip(), entry(value))
    for block in blocks:
        if block in explained:
            out.append(["block", block] + explained[block])
    covered = {}
    for key, value in glossary.items():
        if value.get("kind") != "register":
            continue
        listed = {key}
        for board in (value.get("registers") or {}).values():
            listed.update(board)
        for name in sorted(listed & names):
            covered.setdefault(name, entry(value))
    for name in sorted(covered):
        out.append(["register", name] + covered[name])

    header = [
        "# Our own table, built by Skills/ghidra-ec/scripts/build_glossary.py from the EC reviews'",
        "# glossary (byteripper-EC-analysis results/EC-glossary.json). The expansions come from",
        "# related ITE chips (Chrome EC registers.h, the IT8502E specification), not from an IT8227E",
        "# datasheet. confidence: found = from the source named; inference = the reviews' reading.",
        "kind\tname\tfull\tplain\tconfidence\tsource",
    ]
    text = "\n".join(header + ["\t".join(row) for row in out]) + "\n"
    (reference / "it83xx-glossary.tsv").write_text(text, encoding="utf-8")
    print(f"{len([r for r in out if r[0] == 'block'])} blocks, "
          f"{len([r for r in out if r[0] == 'register'])} registers")


if __name__ == "__main__":
    main()
