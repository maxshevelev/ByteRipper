import hashlib,sys
def hits(f,starts=(0x70A000,0x668000,0x6DA000)):
    d=open(f,'rb').read(); r=[]
    for a in starts:
        h=hashlib.sha256()
        for e in range(a+4096,len(d)+1,4096):
            h.update(d[e-4096:e]); p=d.find(h.copy().digest())
            if p>=0: r.append((hex(a),hex(e),hex(p)))
    return r
for f in sys.argv[1:]: print(f,hits(f))
