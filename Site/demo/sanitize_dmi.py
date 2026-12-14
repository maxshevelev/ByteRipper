"""Copy a dump with the identity in its DMI area replaced by made-up values.
Usage: sanitize_dmi.py asus|acer|hp|huawei|panasonic|apple SOURCE TARGET. The source is only read. No real value is printed.
The values are found by the layout (Packages/UEFIImage/Sources/UEFIImage: GPNVStore, AcerDMIStore, HPDMIArea, InsydeDMIStore,
PanasonicDMIStore, AppleDMIArea); every other copy of them in the file is replaced as well, and the checksums are made right."""
import lzma, re, struct, sys, zlib
kind, src, dst = sys.argv[1:4]
b = bytearray(open(src, 'rb').read()); size = len(b)
KEY = b'DEMO1-BENCH-SAMPL-EKEY2-WIN11'; BLANK = b'ACER0-PLACE-HOLDE-RKEY0-00000'; KEYS = re.compile(rb'(?:[0-9A-Z]{5}-){4}[0-9A-Z]{5}(?![0-9A-Z-])')
swap = {}                                            # old bytes -> new bytes, of one length
def put(old, new):
    old, new = bytes(old), bytes(new)
    assert len(old) == len(new), (len(old), len(new)); swap[old] = new
def uuid(old): return bytes.fromhex('33221100554477') + bytes([old[7]]) + bytes([old[8]]) + bytes.fromhex('99aabbccddeeff')
def text(at): return bytes(b[at:]).split(b'\xff', 1)[0].split(b'\0', 1)[0] if 0 else re.match(rb'[ -~]*', bytes(b[at:at+64])).group()
def sum8(at, n, where): b[where] = 0; b[where] = -sum(b[at:at+n]) & 0xff
def key(buf):                                        # a Windows key is told by its length before it
    return [m.group() for m in KEYS.finditer(bytes(buf)) if buf[m.start()-4:m.start()] == b'\x1d\0\0\0']
for k in key(b): put(k, KEY)

if kind == 'asus':
    for m in re.finditer(rb'GPNV(..)[\0\1](MFG0|CNFG)\0', bytes(b), re.S):
        at, d = m.start(), m.end()
        if m.group(2) == b'MFG0':
            put(text(d), b'RCDEMO000000001'); s = at + 0x39; put(text(s), b'CBGDEMO0001')
        else:
            for o in (0x0c, 0xc4):
                if set(b[at+o:at+o+16]) != {0xff}: put(b[at+o:at+o+16], bytes(range(0x10, 0x20)))
            put(b[at+0xe3:at+0xe9], bytes(b[at+0xe3:at+0xe6]) + b'\0\0\1')
elif kind == 'acer':
    a = next(m.start() - 0x3c for m in re.finditer(rb'\x06\xff\xff\xffAcer', bytes(b)) if (m.start() - 0x3c) % 0x1000 == 0)
    put(b[a:a+22], b'NHQDEMO000000000013400'); put(b[a+0x50:a+0x66], b'NBDEM11000000000013400')
    u = b[a+0x70:a+0x80]; mac = bytes(u[10:13]) + b'\0\0\1'
    put(u, b'\x33\x22\x11\x00\x55\x44' + bytes(u[6:10]) + mac); put(u[10:], mac)
    if set(b[a+0x6a0:a+0x6ad]) != {0xff}: put(b[a+0x6a0:a+0x6ad], b'1000000000001')   # a number of 13 digits and two MAC addresses, where the board has them
    for n, o in enumerate((0x6b0, 0x6d0)):
        if set(b[a+o:a+o+6]) != {0xff}: put(b[a+o:a+o+6], bytes(b[a+o:a+o+3]) + bytes((0, 0, 2 + n)))
elif kind == 'hp':
    for m in re.finditer('HP_MUD\0'.encode('utf-16le'), bytes(b)):
        v = m.end()
        f = lambda o, n: bytes(b[v+o:v+o+2*n]).decode('utf-16le').split('\0')[0].encode()
        if re.fullmatch(rb'[0-9A-Z]{10}', f(0, 20)):
            put(f(0, 20), b'5CGDEMO001'); put(f(0x106, 15), b'CTDEMO00000001'); put(b[v+0x19e:v+0x1ae], uuid(b[v+0x19e:v+0x1ae]))
elif kind == 'huawei':
    p = next(m.end() for m in re.finditer(rb'\$DMI(?=[\1-\x2b].[\0\xff].\0)', bytes(b), re.S) if m.start() % 0x1000 == 0)
    while b[p] not in (0, 0xff):
        n = b[p+3] | b[p+4] << 8; d = bytes(b[p+5:p+n]); t = (b[p], b[p+1])
        if t == (2, 7): put(d, b'PM02DEMO00000001')
        if t in ((1, 7), (3, 7)): put(d, b'7RXPDEMO00000001')
        if t == (1, 8): put(d, uuid(d))
        p += n
elif kind == 'panasonic':
    a = next(m.start() for m in re.finditer(rb'MEI_', bytes(b)) if m.start() % 0x1000 == 0 and b[m.start()+0x3a:m.start()+0x3d] == b'MEI')
    recs = []; p = a + 0x88
    while struct.unpack_from('<I', b, p)[0]: recs.append(struct.unpack_from('<II', b, p)); p += 8
    base = recs[0][1] & ~0xfff; recs = {i: a + adr - base for i, adr in recs}
    put(text(recs[3] + 4), b'DEMO00000000001')       # after u16 length, checksum and one more byte
    put(b[recs[0x1e]+8:recs[0x1e]+0x20], bytes(range(0x18)))
elif kind == 'apple':
    for m in re.finditer(rb'\x03ssn(..)', bytes(b), re.S): put(b[m.end():m.end()+m.group(1)[0]], b'DGKDEMO1' + bytes(b[m.end()+8:m.end()+12]))
    for m in re.finditer(rb'\x03son\x0c\0', bytes(b)): put(b[m.end():m.end()+12], b'000500000001')
    for m in re.finditer(rb'\x16([0-9A-Z]{17})MAC-1', bytes(b)): put(m.group(1), b'C02DEMO000001XG1A')

def replace(buf):
    n = 0
    for o, w in swap.items():
        forms = [(o, w)]
        if all(32 <= c < 127 for c in o): forms += [(o.decode().encode('utf-16le'), w.decode().encode('utf-16le')), (bytes(c ^ 32 for c in o), bytes(c ^ 32 for c in w))]
        for x, y in forms:
            k = buf.find(x)
            while k >= 0: buf[k:k+len(x)] = y; n += 1; k = buf.find(x, k + len(x))
    return n
print('values:', len(swap), ' places:', replace(b))

if kind == 'acer':                                   # the key in the LZMA section is the maker's placeholder, the same in every Acer image; the machine's own is after the NVRAM
    G = bytes.fromhex('98584eee143959429d6edc7bd79403cf')
    for m in list(re.finditer(re.escape(G), bytes(b))):
        s = m.start() - 4; n = int.from_bytes(b[s:s+3], 'little'); doff = struct.unpack_from('<H', b, s+20)[0]
        if b[s+3] != 2: continue
        if n == 0xffffff: n = struct.unpack_from('<I', b, s+4)[0]
        packed = bytes(b[s+doff:s+n]); p0, dic = packed[0], struct.unpack_from('<I', packed, 1)[0]
        try: raw = bytearray(lzma.LZMADecompressor(lzma.FORMAT_ALONE).decompress(packed))
        except lzma.LZMAError: continue
        ks = key(raw)
        if not ks: continue
        for k in ks:
            at = raw.find(k); raw[at:at+29] = BLANK; f = at - 0x14 - 4 - 0x18      # file header, section header, MSDM data
            ln = int.from_bytes(raw[f+0x14:f+0x17], 'little')
            if raw[f+0x13] & 0x40: raw[f+0x11] = 0; raw[f+0x11] = -sum(raw[f+0x18:f+ln]) & 0xff
        replace(raw); flt = [{'id': lzma.FILTER_LZMA1, 'dict_size': dic, 'lc': p0 % 9, 'lp': p0 // 9 % 5, 'pb': p0 // 45, 'mode': lzma.MODE_NORMAL, 'nice_len': 273, 'mf': lzma.MF_BT4, 'depth': 1000}]
        new = lzma.compress(bytes(raw), lzma.FORMAT_RAW, filters=flt)
        new = packed[:5] + struct.pack('<Q', len(raw)) + new
        print('packed again:', len(packed), '->', len(new)); assert len(new) <= len(packed), 'does not fit'
        b[s+doff:s+n] = new + bytes(len(packed) - len(new))
if kind == 'panasonic':
    for r in (3, 0x16, 0x1e):
        at = recs[r]; n16 = struct.unpack_from('<H', b, at)[0]
        sum8(at, n16, at + (2 if r == 3 else 4))
if kind == 'apple':
    for m in re.finditer(rb'(Fsys|Gaid).....(..)', bytes(b), re.S):
        at = m.start(); n = struct.unpack_from('<H', b, at+9)[0]
        if 64 < n <= 0x10000 and at + n <= size and at % 0x100 == 0: struct.pack_into('<I', b, at+n-4, zlib.crc32(b[at:at+n-4]))
assert len(b) == size; left = [o for o in swap if o in b and swap[o] != o]; assert not left
open(dst, 'wb').write(b)
