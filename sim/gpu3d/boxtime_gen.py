#!/usr/bin/env python3
"""boxtime_gen.py DIR OUT: dstrip.nds's 816 boxes (docs/results/dstrip-20261230; DIR: the DS's trip_box.csv, trip_rnd.csv, trip_mtx.csv) for tb_geom --boxtime:
a line a box: its group (0 along the axes, 1 and 2 turned), POLYGON_ATTR's bit 12, the clip matrix, the three words, the cycles by the
rule, the DS's cycles (twice), the DS's result.

The rule (ds-rules R208; NDS_MiSTer 1604cd0651, rtl/video3d/gpu3d_gxclip.sv, by Jamie Blanks, GPL-3.0, has it): 13, and for each of the six faces
  15    out: nothing cuts it and it is beyond a plane, or the far plane cuts it and bit 12 is clear
  38    in; the second face (the right one) 42, the fourth 50
  else  22, 3 for each corner that comes to an axis (z, y, x), 10 for each new one, 9 for each left"""
import csv, sys
from fractions import Fraction
ST = [(-0x800, 0x1000), (0x800, 0x1000), (-0x1800, 0x1000), (-0x1800, 0x3000), (0x1800, 0x1000), (-0x2800, 0x1000)]     # dstrip's six states of an axis
FACES = [[(i, j, k) if a == 0 else (k, i, j) if a == 1 else (j, k, i) for j, k in ((0, 0), (1, 0), (1, 1), (0, 1))] for a in range(3) for i in (0, 1)]
INSIDE = (38, 50, 38, 38, 38, 42)                       # (by FACES' order: the DS takes them as 0 5 2 1 3 4)

def clip(poly, a, s):
    d = lambda v: v[3] - s * v[a]
    out, new = [], 0
    for i, v in enumerate(poly):
        p = poly[i - 1]
        if (d(v) >= 0) != (d(p) >= 0):
            t = Fraction(d(p), d(p) - d(v)); q = [p[k] + (v[k] - p[k]) * t for k in range(4)]; q[a] = s * q[3]; out.append(q); new += 1
        if d(v) >= 0: out.append(v)
    return out, new

def face(q, far, inside):
    side = [[[v[3] - s * v[a] >= 0 for v in q] for s in (1, -1)] for a in range(3)]
    cut = [[any(x) and not all(x) for x in y] for y in side]
    if cut[2][0] and not far: return 15
    if not any(map(any, cut)): return inside if all(all(x) for y in side for x in y) else 15
    c = 22
    for a in (2, 1, 0):
        c += 3 * len(q)
        for s in (1, -1):
            q, new = clip(q, a, s); c += 10 * new
            if not q: return c
    return c + 9 * len(q)

def box(p, m, far):
    co = {}
    for i in range(8):
        k = (i & 1, i >> 1 & 1, i >> 2); v = [p[n] + k[n] * p[3 + n] for n in range(3)] + [0x1000]
        co[k] = [sum(v[r] * m[4 * r + c] for r in range(4)) >> 12 for c in range(4)]
    return 13 + sum(face([co[c] for c in fc], far, i) for fc, i in zip(FACES, INSIDE))

def rows(path): return [{k: int(v) for k, v in r.items()} for r in csv.DictReader(l for l in open(path) if l[0] != '#')]
d = sys.argv[1] + '/'; E = [4096 * (i % 5 == 0) for i in range(16)]
mtx = {r['m']: ([r[f'm{i}'] for i in range(16)], r['far']) for r in rows(d + 'trip_mtx.csv')}
B = [(0, r['far'], E, [ST[r[k]][i] for i in (0, 1) for k in 'xyz'], r) for r in rows(d + 'trip_box.csv')]
B += [(1 if r['m'] % 8 < 4 else 2, mtx[r['m']][1], mtx[r['m']][0], [r[k] for k in 'xyzwhd'], r) for r in rows(d + 'trip_rnd.csv')]
with open(sys.argv[2], 'w') as f:
    for g, far, m, p, r in B:
        w = [p[2 * i] & 0xFFFF | (p[2 * i + 1] & 0xFFFF) << 16 for i in range(3)]
        print(g, far, *m, *w, box(p, m, far), r['t3'] - r['t1'], r['res'], file=f)
print(len(B), 'boxes')
