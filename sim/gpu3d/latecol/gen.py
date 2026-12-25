#!/usr/bin/env python3
"""gen.py OUTDIR: dir_nov, a command stream for the overlapped NORMALs (gpu3d_gxlight2, gpu3d_gxeng NOV), three frames: separate triangles, quads and
strips with 0 to 4 lights, 1 to 3 NORMALs before a vertex and 1 to 5 vertices behind one, in random orders, with COLORs, materials, light changes, texture
coordinates and matrix products between them; every vertex colour is in the polygon records."""
import os, random, struct, sys
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
b = bytearray(b'NDSGX001'); b += b'V' + struct.pack('<I', 0) + bytes(9)
for sz in (0x20000, 0x20000, 0x20000, 0x20000, 0x10000, 0x4000, 0x4000, 0x8000, 0x4000): b += bytes(sz)
def C(c, *ps):
    for p in ps or (0,): b.extend(b'C' + struct.pack('<BI', c, p & 0xFFFFFFFF))
ONE = 0x1000
for fr in range(3):
    r = random.Random(fr + 11); j = lambda s: r.randrange(-s, s + 1)
    C(0x10, 0); C(0x15); C(0x10, 2); C(0x15); C(0x60, 0xBFFF0000)
    C(0x34, *(r.getrandbits(32) for _ in range(32)))
    for l in range(4): C(0x32, l << 30 | r.getrandbits(30)); C(0x33, l << 30 | r.getrandbits(15))
    for i in range(560):
        k = r.randrange(12)
        if k == 0: C(0x30, r.getrandbits(31))
        if k == 1: C(0x31, r.getrandbits(31))
        if k == 2: C(0x32, r.getrandbits(32))
        if k == 3: C(0x33, r.getrandbits(32))
        if k == 4: C(0x1A, *(ONE + j(0x80) if q % 4 == 0 else j(0x100) for q in range(9)))
        if k == 5: C(0x15)
        n = r.choice((0, 1, 1, 2, 3, 4)); t = i % 4; nv = (3, 4, r.randrange(3, 8), 2 * r.randrange(2, 4))[t] * (1 if t > 1 else r.randrange(1, 4))
        C(0x29, 0x001F00C0 | sum(1 << l for l in r.sample(range(4), n))); C(0x2A, r.randrange(2) << 30 | 3 << 20 | 3 << 23 | 7 << 26); C(0x40, t)
        left = 0; d = r.randrange(4)                   # 0: a NORMAL each; 1: one for several; 2: several before one; 3: any
        for v in range(nv):
            if left == 0:
                for _ in range((1, 1, r.randrange(1, 4), r.randrange(1, 4))[d]): C(0x21, r.getrandbits(30))
                left = (1, r.randrange(1, 6), 1, r.randrange(1, 6))[d]
                if r.random() < .06: C(0x20, r.randrange(0x8000))
            left -= 1
            if r.random() < .3: C(0x22, r.getrandbits(32) & 0x07FF07FF)
            p = (j(0xC00), j(0xC00), j(0x600))
            if r.random() < .5: C(0x24, sum((x >> 6 & 0x3FF) << 10 * q for q, x in enumerate(p)))
            else: C(0x23, (p[0] & 0xFFFF) | (p[1] & 0xFFFF) << 16, p[2] & 0xFFFF)
        if r.random() < .8: C(0x41)
    C(0x50, 0)
    b.extend(b'F' + struct.pack('<IIIII', 2 * fr + 1, 0, 0, 0, 0) + b'\0' + bytes(80) + struct.pack('<II', 0, 0) + bytes(32) + struct.pack('<II', 0x3F000000 | (31 << 16), 0x7FFF))
open(os.path.join(out, 'dir_nov.gx.bin'), 'wb').write(b)
