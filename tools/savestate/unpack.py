#!/usr/bin/env python3
"""unpack.py FILE.sta OUTDIR: a Pocket save state (or its NDSS block) -> its memories and registers, for reading (sw/savestate/ss9.c)."""
import struct, sys, os
BLK = 16384
def unlz(b):
    o = bytearray(); i = 0; e = len(b)
    while i < e:
        t = b[i]; i += 1; l = t >> 4
        if l == 15:
            while True:
                c = b[i]; i += 1; l += c
                if c != 255: break
        o += b[i:i+l]; i += l
        if i >= e: break
        off = b[i] | b[i+1] << 8; i += 2; l = t & 15
        if l == 15:
            while True:
                c = b[i]; i += 1; l += c
                if c != 255: break
        l += 4
        if not off or off > len(o): raise ValueError('bad offset')
        for _ in range(l): o.append(o[-off])
    if len(o) != BLK: raise ValueError(f'block {len(o)}')
    return bytes(o)
def load(fn):
    d = open(fn, 'rb').read(); k = d.find(b'NDSS')
    if k < 0: raise SystemExit('no NDSS block')
    magic, ver, n, summ, game, main = struct.unpack_from('<6I', d, k); s = d[k:k+n]
    x = 0
    for w in struct.unpack_from(f'<{(n-0x800)//4}I', s, 0x800): x = ((x << 1 | x >> 31) & 0xFFFFFFFF) ^ w
    r = dict(at=k, ver=ver, bytes=n, sum_ok=x == summ, game=struct.pack('<I', game).decode('latin1'), main_bytes=main)
    r['itcm'] = s[0x800:0x8800]; r['dtcm'] = s[0x8800:0xC800]; p = 0xC800
    def region(size):
        nonlocal p
        o = bytearray()
        for _ in range(size // BLK):
            h, = struct.unpack_from('<I', s, p); p += 4
            if h == 0: o += bytes(BLK); continue
            z = s[p:p+h]; p += (h + 3) & ~3
            o += z if h == BLK else unlz(z)
        return bytes(o)
    r['main'] = region(main); r['wram'] = region(0x18000); r['kept'] = region(0x4000); r['vram'] = region(0xA4000); r['last'] = region(BLK)
    return r
N9 = 'r0 r1 r2 r3 r4 r5 r6 r7 r8 r9 r10 r11 r12 sp_usr lr_usr sp_irq lr_irq spsr_irq sp_svc lr_svc spsr_svc sp_abt lr_abt spsr_abt sp_und lr_und spsr_und pc cpsr ctl'.split()
def ss(r):
    w = struct.unpack_from('<512I', r['last'], 0x1000); o = {}; p = 0
    for c in ('r9', 'r7'): o[c] = dict(zip(N9, w[p:p+30])); p += 30
    o['slept'] = w[p]; p += 1
    for c in ('c9', 'c7'):
        t = [w[p] & 0xFFFF, w[p] >> 16, w[p+1] & 0xFFFF, w[p+1] >> 16]; o[c] = dict(tmr=t, dma=w[p+2:p+6], rxn=w[p+6], rx=w[p+7:p+7+16]); p += 23
    o['cp15'] = w[p:p+15]; p += 15; o['snd'] = w[p:p+16]; p += 16
    o['gxstat'], o['capcnt'], o['pm0'], o['if9'], o['if7'] = w[p:p+5]
    return o
if __name__ == '__main__':
    r = load(sys.argv[1]); d = sys.argv[2]; os.makedirs(d, exist_ok=True)
    for k in ('itcm', 'dtcm', 'main', 'wram', 'kept', 'vram', 'last'): open(f'{d}/{k}.bin', 'wb').write(r[k])
    k9 = lambda a, n=4: int.from_bytes(r['kept'][a:a+n], 'little'); k7 = lambda a, n=4: int.from_bytes(r['kept'][0x2000+a:0x2000+a+n], 'little')
    o = ss(r); H = lambda v: ' '.join(f'{x:x}' for x in v)
    print({k: r[k] for k in ('at', 'ver', 'bytes', 'sum_ok', 'game', 'main_bytes')})
    for c in ('r9', 'r7'): print(c, ' '.join(f'{k}={v:x}' for k, v in o[c].items()))
    print('slept', o['slept'], 'if9 %x if7 %x gxstat %x capcnt %x pm0 %x' % (o['if9'], o['if7'], o['gxstat'], o['capcnt'], o['pm0']))
    for c in ('c9', 'c7'): print(c, 'tmr', H(o[c]['tmr']), 'dma', H(o[c]['dma']), 'rxn', o[c]['rxn'], H(o[c]['rx'][:o[c]['rxn']]))
    print('cp15', H(o['cp15'])); print('snd', H(o['snd']))
    for n, k in (('9', k9), ('7', k7)):
        print(f'ARM{n} DISPSTAT {k(4,2):x} IME {k(0x208):x} IE {k(0x210):x} EXMEM/WRAMSTAT {k(0x204,2):x} IPCSYNC {k(0x180,2):x} FIFOCNT {k(0x184,2):x} KEYCNT {k(0x132,2):x} AUXSPI {k(0x1A0,2):x} ROMCTRL {k(0x1A4):x}')
        print('   dma', ' | '.join(H((k(0xB0+12*i), k(0xB4+12*i), k(0xB8+12*i))) for i in range(4)), 'tmr', H(k(0x100+4*i) for i in range(4)))
    print('POWCNT1 %x VRAMCNT %s WRAMCNT %x DISP3DCNT %x BOOTCTL %x SOUNDCNT %x POWCNT2 %x' % (k9(0x304,2), H(k9(0x240+i,1) for i in (0,1,2,3,4,5,6,8,9)), k9(0x247,1), k9(0x60,2), k9(0xF00), k7(0x500,2), k7(0x304,2)))
    for e, n in ((0, 'A'), (0x1000, 'B')):
        print(f'2D {n} DISPCNT {k9(e):x} BGCNT', H(k9(e+8+2*i,2) for i in range(4)), 'WIN', H(k9(e+0x40+2*i,2) for i in range(6)), 'BLD %x %x %x' % (k9(e+0x50,2), k9(e+0x52,2), k9(e+0x54,2)), 'MBRIGHT %x' % k9(e+0x6C,2))
