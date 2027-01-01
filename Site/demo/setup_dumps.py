# python3 setup_dumps.py DUMP OUTDIR: the three dumps of the film on dragging, in OUTDIR/ru and OUTDIR/en: the Acer demo dump as it is,
# the same after a change of BIOS settings, and after a reset to factory settings. They are made, not read from a board.
# Written the way the firmware's own variable store does it: the Setup record in force is marked deleted (3F -> 3C) and a new one is appended.
import struct, sys
from pathlib import Path
src, out = Path(sys.argv[1]).read_bytes(), Path(sys.argv[2])
HEAD, EARLIER, LIVE, LAST, END = 60, 0x683FAB, 0x685110, 0x694487, 0x694581  # Setup before the last change, Setup in force, the last MemoryOverwriteRequestControl, the free space
def size(at): n, d = struct.unpack_from("<II", src, at + 36); return HEAD + n + d
def append(image, at, old, record):
    assert image[at:at + len(record)] == b"\xff" * len(record)
    image[old + 2] = 0x3C; image[at:at + len(record)] = record
    return at + len(record)
live, earlier = src[LIVE:LIVE + size(LIVE)], src[EARLIER:EARLIER + size(LIVE)]
assert live[HEAD:HEAD + 10] == "Setup".encode("utf-16le")
data = size(LIVE) - struct.unpack_from("<I", src, LIVE + 40)[0]
changed = live[:data] + earlier[data:]  # the settings of the record before it: two bytes differ
after = bytearray(src); end = append(after, END, LIVE, changed)
reset = bytearray(after); end = append(reset, end, END, live); append(reset, end, LAST, src[LAST:LAST + size(LAST)])
for lang, names in {"ru": ("До настройки", "После настройки", "После сброса"), "en": ("Before changes", "After changes", "After reset")}.items():
    (out / lang).mkdir(parents=True, exist_ok=True)
    for name, image in zip(names, (src, after, reset)): (out / lang / f"{name}.bin").write_bytes(image)
