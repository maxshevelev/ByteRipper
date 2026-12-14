# no real identifier of the board may be left in FILE..., in ASCII, UTF-16 or as raw bytes
import sys,re  # run beside board.orig, the dump as it was read
o=open('board.orig','rb').read(); a=0x668000
vals=[o[a+s:a+s+l] for s,l in ((0,22),(0x50,22),(0x70,16),(0x130,6),(0x6a0,13),(0x6b0,6),(0x6d0,6))]
m=re.search(rb'(?:[0-9A-Z]{5}-){4}[0-9A-Z]{5}',o[0x6DA000:0x6DB000]); vals.append(m.group())
for f in sys.argv[1:]:
    t=open(f,'rb').read(); print(f.split('/')[-1],[t.count(v)+t.count(v.decode('latin1').encode('utf-16le')) for v in vals])
