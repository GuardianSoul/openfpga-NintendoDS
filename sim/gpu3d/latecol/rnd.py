#!/usr/bin/env python3
"""rnd.py SEED OUT: a random light stream, three frames (gpu3d_gxeng's late colors and what stands around them). Primitives of all four kinds with 0 to 4
lights; a NORMAL a vertex, one for several, several before one; between any two commands now and then a few NOPs, so that every
pair of clocks is met; the six vertex commands, COLOR and TEXCOORD between vertices; between primitives materials, light changes, SHININESS, matrix
commands, BOX_TEST, POS_TEST, VEC_TEST, TEXIMAGE_PARAM with every texture coordinate source, unclosed lists. The flavor (how full of each) is the seed's.
Seeds over 300: random viewports and a projection as well."""
import random, struct, sys
seed, out = int(sys.argv[1]), sys.argv[2]; R = random.Random(seed * 7919 + 5); ONE = 0x1000
b = bytearray(b'NDSGX001'); b += b'V' + struct.pack('<I', 0) + bytes(9)
for sz in (0x20000, 0x20000, 0x20000, 0x20000, 0x10000, 0x4000, 0x4000, 0x8000, 0x4000): b += bytes(sz)
pn = R.choice((0, 0, .02, .1, .3)); nl0 = R.choice((None, None, 1, 2, 3, 4)); dens = R.choice((1, 1, 3, 6)); tcp = R.choice((0, .3, 1)); mixv = R.random() < .7
def raw(c, *ps):
    for p in ps or (0,): b.extend(b'C' + struct.pack('<BI', c, p & 0xFFFFFFFF))
def C(c, *ps):
    raw(c, *ps)
    if R.random() < pn: raw(0x00, *([0] * R.randrange(1, 6)))
j = lambda s: R.randrange(-s, s + 1); u16 = lambda v: v & 0xFFFF
def vtx(p, k, last):
    x, y, z = p
    if k == 0x23: C(0x23, u16(x) | u16(y) << 16, u16(z))
    elif k == 0x24: C(0x24, (x >> 6 & 0x3FF) | (y >> 6 & 0x3FF) << 10 | (z >> 6 & 0x3FF) << 20)
    elif k == 0x25: C(0x25, u16(x) | u16(y) << 16)
    elif k == 0x26: C(0x26, u16(x) | u16(z) << 16)
    elif k == 0x27: C(0x27, u16(y) | u16(z) << 16)
    else: C(0x28, (j(200) & 0x3FF) | (j(200) & 0x3FF) << 10 | (j(100) & 0x3FF) << 20)
def vport():                                        # any rectangle on the screen: at 256 x 192 the viewport product's low bits are always 0
    x, y = sorted(R.randrange(256) for _ in '12'), sorted(R.randrange(192) for _ in '12'); return x[0] | y[0] << 8 | x[1] << 16 | y[1] << 24
rot = lambda: [ONE + j(0x200) if q % 4 == 0 else j(0x280) for q in range(9)]
for fr in range(3):
    raw(0x10, 0); raw(0x15)
    if seed > 300:                              # a projection: W from the vertex' z (at W = 1.0, a power of two, a division's low bits never matter)
        m = [ONE if q % 5 == 0 else 0 for q in range(16)]; m[11] = R.choice((-1, 1)) * R.randrange(0x400, 0x1400); m[15] = R.randrange(0xE00, 0x2400); m[3], m[7] = j(0x180), j(0x180); raw(0x16, *m)
    raw(0x10, 3); raw(0x15); raw(0x10, 2); raw(0x15); raw(0x60, vport() if seed > 300 else 0xBFFF0000)
    raw(0x34, *(R.getrandbits(32) for _ in range(32))); raw(0x30, R.getrandbits(31)); raw(0x31, R.getrandbits(32))
    for l in range(4): raw(0x32, l << 30 | R.getrandbits(30)); raw(0x33, l << 30 | R.getrandbits(15))
    npol = nver = 0; depth = 0
    while npol < 1500 and nver < 4800:
        if seed > 300 and R.random() < .1: C(0x60, vport())
        for _ in range(R.randrange(0, 3 * dens) // 2):
            k = R.randrange(20)
            if k in (0, 1, 2): C(0x30, R.getrandbits(31))
            elif k in (3, 4): C(0x31, R.getrandbits(32))
            elif k in (5, 6): C(0x32, R.getrandbits(32))
            elif k in (7, 8): C(0x33, R.getrandbits(32))
            elif k == 9: C(0x34, *(R.getrandbits(32) for _ in range(32)))
            elif k == 10: C(0x1A, *rot())
            elif k == 11: C(0x15)
            elif k == 12: C(0x1C, j(0x200), j(0x200), j(0x200))
            elif k == 13:
                if depth < 20: C(0x11); depth += 1
            elif k == 14:
                if depth: C(0x12, 1); depth -= 1
            elif k == 15:                               # boxes well inside or well outside
                a = R.choice((0x100, 0x100, 0x3000, -0x3800)); C(0x70, u16(a) | 0x80 << 16, u16(-0x40) | 0x200 << 16, 0x200 | 0x180 << 16)
            elif k == 16: C(0x71, u16(j(0x800)) | u16(j(0x800)) << 16, u16(j(0x400)))
            elif k == 17: C(0x72, R.getrandbits(30))
            elif k == 18: C(0x2A, R.randrange(4) << 30 | R.randrange(4) << 20 | R.randrange(4) << 23 | R.randrange(1, 8) << 26)
            else: C(0x2B, R.getrandbits(13))
        n = nl0 if nl0 is not None and R.random() < .85 else R.randrange(5); t = R.randrange(4)
        nv = (3, 4, R.randrange(3, 10), 2 * R.randrange(2, 6))[t] * (1 if t > 1 else R.randrange(1, 4)); npol += (nv // 3, nv // 4, nv - 2, nv // 2 - 1)[t]; nver += nv + 1
        C(0x29, R.choice((0xC0, 0xC0, 0xC0, 0x80, 0x40)) | R.randrange(1, 32) << 16 | R.randrange(64) << 24 | sum(1 << l for l in R.sample(range(4), n))); C(0x40, t)
        left = 0; d = R.randrange(5); vk = R.choice((0x23, 0x24)); s = R.choice((0xC00, 0xC00, 0xC00, 0x1800))
        for v in range(nv):
            if left == 0:
                for _ in range((1, 1, R.randrange(1, 4), R.randrange(1, 4), 1)[d]): C(0x21, R.getrandbits(30))
                left = (1, R.randrange(1, 6), 1, R.randrange(1, 6), 99)[d]
                if R.random() < .04: C(0x20, R.randrange(0x8000))
                if R.random() < .04: C(R.choice((0x30, 0x31)), R.getrandbits(31))
            left -= 1
            if R.random() < tcp: C(0x22, R.getrandbits(32) & 0x07FF07FF)
            if mixv or v == 0: vk = R.choice((0x23, 0x24, 0x24)) if v == 0 else R.choice((0x23, 0x24, 0x24, 0x25, 0x26, 0x27, 0x28))
            vtx((j(s), j(s), j(s // 2)), vk, v == nv - 1)
        if R.random() < .85: C(0x41)
    sw = R.randrange(4); raw(0x50, sw)          # (the frame record carries it too: the model takes it from there)
    b.extend(b'F' + struct.pack('<IIIII', 2 * fr + 1, 0, 0, 0, sw) + b'\0' + bytes(80) + struct.pack('<II', 0, 0) + bytes(32) + struct.pack('<II', 0x3F000000 | (31 << 16), 0x7FFF))
open(out, 'wb').write(b)
