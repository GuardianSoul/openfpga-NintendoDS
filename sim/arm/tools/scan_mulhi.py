#!/usr/bin/env python3
"""scan_mulhi.py ROMDIR: counts the instruction pairs of rule R419 in the ARM9 code (main program and overlays, unpacked) of every .nds there"""
import struct,sys,os,glob
def blz(d):
    if len(d)<8: return None
    end,add=struct.unpack('<II',d[-8:]); hl=end>>24; cl=end&0xFFFFFF
    if not(8<=hl<=11) or cl>len(d) or cl<hl or add==0 or add>16<<20: return None
    out=bytearray(d+bytes(add)); s=len(d)-hl; e=len(d)-cl; w=len(out)
    try:
        while s>e:
            s-=1; f=out[s]
            for _ in range(8):
                if s<=e: break
                if f&0x80:
                    s-=2; v=out[s]|out[s+1]<<8; n=(v>>12)+3; o=(v&0xFFF)+3
                    for _ in range(n):
                        w-=1
                        if w+o>=len(out): return None
                        out[w]=out[w+o]
                else: s-=1; w-=1; out[w]=out[s]
                f=f<<1&0xFF
    except IndexError: return None
    return bytes(out)
def dest(w):   # register written, for the kinds that make the hi step wait; and whether it is SMLAxy/SMLAWy
    if w>>28==15: return None,False
    if (w&0x0E100090)==0x00100090 and (w>>5&3)!=0: return w>>12&15,False          # LDRH/LDRSB/LDRSH
    if (w&0x0C500000)==0x04500000 and not((w>>25&1) and (w>>4&1)): return w>>12&15,False   # LDRB
    if (w&0x0F900090)==0x01000080:
        op=w>>21&3
        if op==2: return w>>16&15,False
        acc=op==0 or (op==1 and not w>>5&1)
        return w>>16&15,acc
    return None,False
def lng(w):    # unconditional long multiply: (kind, S, RdHi)
    if w>>28!=14: return None
    if (w&0x0F8000F0)==0x00800090:
        lo,hi,rm,rs=w>>12&15,w>>16&15,w&15,w>>8&15
        if 15 in(lo,hi,rm,rs) or lo==hi: return None
        return w>>21&1,w>>20&1,hi
    if (w&0x0FF00090)==0x01400080:
        lo,hi=w>>12&15,w>>16&15
        if 15 in (lo,hi,w&15,w>>8&15) or lo==hi: return None
        return 1,0,hi
def scan(b):
    n=p=s=th=0; ex=[]
    ws=struct.unpack('<%dI'%(len(b)//4),b[:len(b)&~3])
    for i in range(1,len(ws)):
        l=lng(ws[i])
        if not l: continue
        n+=1; s+=l[1]
        d,a=dest(ws[i-1])
        if (l[0] and d is not None and d==l[2]) or (a and l[1]): p+=1; ex.append((i*4,ws[i-1],ws[i])); th+=(ws[i-1]>>24&0xF0)==0xD0 and ws[i-1]>>28!=14
    return n,s,p,ex
T=[0]*4
for f in sorted(glob.glob(sys.argv[1]+'/**/*.nds',recursive=True)):
    with open(f,'rb') as h:
        hd=h.read(0x200)
        if len(hd)<0x200: continue
        o9,_,_,z9=struct.unpack('<4I',hd[0x20:0x30]); ov,ovz=struct.unpack('<2I',hd[0x50:0x58]); fat,_=struct.unpack('<2I',hd[0x48:0x50])
        def rd(a,n): h.seek(a); return h.read(n)
        if z9>8<<20: continue
        a9=rd(o9,z9); parts=[blz(a9) or a9]; c=int(parts[0] is not a9)
        if ovz<1<<16:
            t=rd(ov,ovz)
            for i in range(0,len(t)-31,32):
                e=struct.unpack('<8I',t[i:i+32]); a,b=struct.unpack('<2I',rd(fat+8*e[6],8))
                if 0<b-a<8<<20:
                    r=rd(a,b-a); parts.append((blz(r) if e[7]>>24&1 else None) or r)
    r=[scan(x) for x in parts]; n,s,p=(sum(x[k] for x in r) for k in range(3)); T=[T[0]+1,T[1]+n,T[2]+s,T[3]+p]
    ex=[(i,)+y for i,x in enumerate(r) for y in x[3]]
    print(f"{os.path.basename(f)[:44]:44s} parts {len(parts):3d} long mul {n:6d} S {s:4d} pairs {p}", ' '.join(f"{i}:{a:x}:{u:08x},{v:08x}" for i,a,u,v in ex[:3]))
print("all: roms %d, long multiplies %d, with S %d, pairs %d"%tuple(T))
