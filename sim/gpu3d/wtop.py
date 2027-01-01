# wtop.py LIST OUT N: tallies the W-buffered polygons' highest nibble of W over the scene files in LIST, then writes N of its scenes six times, every such polygon's W moved
# so that its highest nibble in use is 0 to 5 (the vertices' 16-bit W made again as the geometry engine does)
import struct,sys,os,collections
def walk(b):
    e=32+64+16+32+655360; n=struct.unpack_from('<I',b,e)[0]; e+=4
    for i in range(n):
        nv=struct.unpack_from('<I',b,e)[0]; wb=b[e+17]; e+=18; yield e,nv,wb; e+=32*nv
def top(m): return max(0,(m.bit_length()-1)//4)
L=open(sys.argv[1]).read().split(); O=os.path.abspath(sys.argv[2]); N=int(sys.argv[3]); os.makedirs(O,exist_ok=True); T=collections.Counter(); c=[]
for p in L:
    b=open(p,'rb').read(); k=0
    for e,nv,wb in walk(b):
        if wb: m=0; k+=1; [m:=m|struct.unpack_from('<I',b,e+32*j+8)[0] for j in range(nv)]; T[top(m)]+=1
    if k: c.append((k,p))
print('polygons by highest nibble',sorted(T.items()),'scenes with a W buffer',len(c)); c.sort(reverse=True); out=[]
for k,p in c[:N]:
    for t in range(6):
        b=bytearray(open(p,'rb').read())
        for e,nv,wb in walk(b):
            if not wb: continue
            z=[struct.unpack_from('<I',b,e+32*j+8)[0] for j in range(nv)]; m=0
            for q in z: m|=q
            s=4*(t-top(m)); z=[max(1,q<<s if s>=0 else q>>-s) for q in z]
            for j,q in enumerate(z): struct.pack_into('<II',b,e+32*j+8,q,q<<(12-4*t) if t<4 else q>>(4*t-12))
        f=O+'/w%d_%s'%(t,os.path.basename(p)); open(f,'wb').write(b); out.append(f)
open(O+'/list','w').write('\n'.join(out)+'\n'); print(len(out),'scenes')
