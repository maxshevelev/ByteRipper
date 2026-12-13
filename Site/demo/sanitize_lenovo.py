"""Copy a Lenovo dump with the identity in its LENV blocks replaced by made-up values.
Usage: sanitize_lenovo.py SOURCE TARGET. The source is only read. No real value is printed."""
import struct, sys
src, dst = sys.argv[1:3]
b = bytearray(open(src, 'rb').read())
NS = bytes([0x55,0x57,0x0e,0xc2,0x69,0x11,0x56,0x4c,0xa4,0x8a,0x98,0x24,0xab,0x43])
KEEP = {0x0100, 0x0200, 0x0f00, 0x1000}          # board name, model, platform: not personal
FAKE = {0x0400: b'PF0DEMO1', 0x000b: b'1234567890123'}
KEY = b'DEMO1-BENCH-SAMPL-EKEY2-WIN11'
def fit(v, n): return (v * (n // len(v) + 1))[:n]
def fake(t, d):
    if t in KEEP: return d
    if t == 0x0001 and len(d) >= 49: return d[:20] + KEY + d[49:]
    if t == 0x0500 and len(d) == 16: return bytes.fromhex('33221100554477668899aabbccddeeff')
    n = len(d.rstrip(b'\0'))
    if t in FAKE: return fit(FAKE[t], n) + d[n:]
    if n >= 8 and all(32 <= c < 127 for c in d[:n]):
        return bytes(ord('0') if 48 <= c < 58 else ord('X') if chr(c).isalpha() else c for c in d[:n]) + d[n:]
    return d
old, blocks = set(), 0
for at in range(0, len(b) - 0x1000 + 1, 0x1000):
    if b[at:at+4] != b'LENV': continue
    count, key = struct.unpack_from('<I', b, at+8)[0], b[at+13]
    body = bytearray(c ^ key for c in b[at+16:at+0x1000]); p = 0; seen = []
    if count > 200: continue
    for _ in range(count):
        n = struct.unpack_from('<I', body, p+16)[0]
        if n > len(body) - p - 24: sys.exit('entry does not fit: not an encoded block')
        t = struct.unpack_from('<H', body, p+14)[0]; d = bytes(body[p+24:p+24+n])
        f = fake(t, d) if body[p:p+14] == NS else d
        if f != d:
            old.add(d[20:49] if t == 1 else d.rstrip(b'\0')); body[p+24:p+24+n] = f
        seen.append(f'{t:04X}:{n}{"*" if f != d else ""}'); p += 24 + n
    enc = bytes(c ^ key for c in body); b[at+16:at+0x1000] = enc
    struct.pack_into('<H', b, at+14, sum(enc) & 0xffff)
    blocks += 1; print(f'block at {at:#x}, {count} entries:', ' '.join(seen))
if not blocks: sys.exit('no LENV block')
left = 0
for v in old:
    if len(v) < 8: continue
    for w in (v, v.decode('latin1').encode('utf-16le')):
        k = b.find(w)
        while k >= 0:
            b[k:k+len(w)] = fit(b'X\0' if len(w) != len(v) else b'X', len(w)); left += 1; k = b.find(w)
print('copies elsewhere replaced:', left)
# A memory module's own serial number and lot, where the firmware keeps its SPD (module maker, place, date, serial, part number).
import re
mods = 0
for m in list(re.finditer(rb'[\x80-\xff][\x80-\xff].{3}(.{4})(HM|M4|CT|KF|KV)[0-9A-Z][0-9A-Z-]{8,}', bytes(b), re.S)):
    s = m.group(1); k = b.find(s)
    while k >= 0: b[k:k+4] = b'\x12\x34\x56\x78'; mods += 1; k = b.find(s, k+4)
    n = re.compile(rb'\xff?(TH[0-9A-Z]{8,})').search(b, m.end(), m.end() + 40)
    if n: b[n.start(1)+2:n.end(1)] = b'0' * (n.end(1) - n.start(1) - 2)
print('memory module serials replaced:', mods)
open(dst, 'wb').write(b)
