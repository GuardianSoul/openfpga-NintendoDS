#!/usr/bin/env python3
"""The depth down a polygon's edge (R229): the 13 zedge pictures of the DS run of 2026-12-30 (sw/hwref/dstrip/zedge.c).
  zedge.py rule CAPTURES       each line's switch from green to red bounds the DS's depth there; the rule and near misses against the bounds
  zedge.py scenes CAPTURES OUT the pictures as scene files for the raster bench (OUT/zNN.scn) and OUT/zedge.txt: name, scene, capture
CAPTURES: the folder with trip_zNN.bin (256 x 192 dots of 16 bits)"""
import struct, sys
from pathlib import Path
B, O = 1100, [-512, -256, -128, -64, -32, -24, -16, -12, -8, -6, -4, -3, -2, -1, 0, 1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 64, 128, 256, 512]
P = [(24001, 0, (191,)), (24001, 0, (129, 63)), (24001, 0, (65, 96, 31)), (24001, 0, (17, 33, 50, 92)), (24001, 0, (192,)), (24001, 1, (191,)),
     (24001, 1, (65, 96, 31)), (11003, 0, (192,)), (11003, 0, (191,)), (11003, 0, (129, 63)), (11003, 0, (65, 96, 31)), (11003, 0, (17, 33, 50, 92)),
     (0, 1, (65, 96, 31))]


def ref(n, up, l, y):                                   # the red quad's depth, as zedge.c draws it (15 bits)
    f = 13 if l <= 64 else 14 if l <= 128 else 15
    d = (n * 512 * y * ((1 << f) // l) >> f) & ~7
    return B + (d >> 9) + 1 if up else B + n - ((d + 511) >> 9)


def bounds(cap):                                        # (n, l, y) -> lo, hi of the DS's depth difference from the upper side, in 24-bit steps
    out = []
    for k, (n, up, ls) in enumerate(P):
        m = struct.unpack('<49152H', (cap / f'trip_z{k:02d}.bin').read_bytes()); at = 0
        for l in ls:
            for y in range(1, l - 1):                    # (the first line and the last are not judged)
                g = [all((m[256 * (at + y) + 8 * i + x] & 0x7FFF) == 31 << 5 for x in range(2, 6)) for i in range(29)]
                c = sum(g); assert g == [True] * c + [False] * (29 - c) and 0 < c < 29, (k, l, y)
                a, b, r = O[c - 1], O[c], ref(n, up, l, y)
                out.append((k, n, l, y) + (((r - B - b) * 512, (r - B - a) * 512 - 1) if up else ((B + n + a - r) * 512 + 1, (B + n + b - r) * 512)))
            at += l
    return out


def rule(cap):
    bs = bounds(cap); flat = sum(b[1] == 0 for b in bs); bs = [b for b in bs if b[1]]
    def fac(q, k): return lambda d, y, l: d * (y * ((1 << k) // l) >> (k - q)) >> q
    forms = {'9 bits, floor(2^18 / lines)': fac(9, 18), '9 bits, exact quotient': lambda d, y, l: d * (y * 512 // l) >> 9, '9 bits, floor(2^17 / lines)': fac(9, 17),
             '9 bits, floor(2^19 / lines)': fac(9, 19), '8 bits, 2^18': fac(8, 18), '10 bits, 2^18': fac(10, 18), '17 bits (DS_LIN17)': lambda d, y, l: d * ((y << 17) // l) >> 17,
             'the fit of before': lambda d, y, l: (d * y * ((1 << (13 if l <= 64 else 14 if l <= 128 else 15)) // l) >> (13 if l <= 64 else 14 if l <= 128 else 15)) & ~7}
    print(f'{len(bs)} lines judged on slopes, {flat} on the flat control')
    for s, f in forms.items(): print(f'{sum(not lo <= f(n * 512, y, l) <= hi for _, n, l, y, lo, hi in bs):5d} lines off   {s}')


def scenes(cap, out):
    out.mkdir(parents=True, exist_ok=True); idx = []
    for k, (n, up, ls) in enumerate(P):
        polys, at = [], 0
        def quad(x0, x1, y0, y1, d0, d1, c):
            polys.append((y1, y0, struct.pack('<IIIIBB', 4, 0x001F00C0, 0, 0, 1, 0) + b''.join(
                struct.pack('<iiIIiiihh', x, y, d << 9, 0x4000, *((511, 0, 0) if c else (0, 511, 0)), 0, 0) for x, y, d in ((x0, y0, d0), (x0, y1, d1), (x1, y1, d1), (x1, y0, d0)))))
        for l in ls:
            for y in range(l): quad(0, 256, at + y, at + y + 1, ref(n, up, l, y), ref(n, up, l, y), 1)
            at += l
        at = 0
        for l in ls:
            for i, o in enumerate(O): quad(8 * i, 8 * i + 8, at, at + l, o + B + (0 if up else n), o + B + (n if up else 0), 0)
            at += l
        polys.sort(key=lambda p: p[:2])                  # opaque polygons by their lower edge, then the upper; else as given
        head = b'G3DSCN01' + struct.pack('<6I', 0, 0, 63 << 24 | 31 << 16, 0x7FFF, 0, 0) + bytes(64 + 16 + 32 + (512 + 128) * 1024) + struct.pack('<I', len(polys))
        f = out / f'z{k:02d}.scn'; f.write_bytes(head + b''.join(p[2] for p in polys)); idx.append(f'zedge{k:02d} {f} {cap}/trip_z{k:02d}.bin')
    (out / 'zedge.txt').write_text('\n'.join(idx) + '\n')


if sys.argv[1] == 'rule': rule(Path(sys.argv[2]))
else: scenes(Path(sys.argv[2]), Path(sys.argv[3]))
