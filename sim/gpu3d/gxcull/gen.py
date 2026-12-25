#!/usr/bin/env python3
"""gen.py N SEED OUT [one]: random polygons for tb_gxcull.sv, with the verdict of the microcode's cull (ucode.py SUBPC .. CULLDOT, CULLBIG:
melonDS's, bit for bit). A line: how many of its three vertices are new (a strip's: 1), which two older ones they join (swap: a strip's odd
triangles), x y w of the new ones (hex, nine words, the unused 0), POLYGON_ATTR bits 7:6, dead (the job ends without waiting for its verdict),
job (the clocks the job takes at least), gap (idle clocks before the polygon), rej fac. "one": gpu3d_gxcull1's: a polygon with a word beyond 24 bits
and sign gets the exact determinant's verdict (the number of verdicts this changes goes to stderr)."""
import random, sys
n, seed, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
R = random.Random(seed)
def s32(v): v &= 0xFFFFFFFF; return v - (1 << 32) if v >> 31 else v
def s64(v): v &= (1 << 64) - 1; return v - (1 << 64) if v >> 63 else v
def cull(v0, v1, v2, at):
    d0 = [s32(a - b) for a, b in zip(v0, v1)]; d2 = [s32(a - b) for a, b in zip(v2, v1)]       # x, y, w
    X = s64(d0[1] * d2[2] - d0[2] * d2[1]); Y = s64(d0[2] * d2[0] - d0[0] * d2[2]); Z = s64(d0[0] * d2[1] - d0[1] * d2[0])
    while any(v != s32(v) for v in (X, Y, Z)): X >>= 4; Y >>= 4; Z >>= 4
    return verdict(s64(v1[0] * X + v1[1] * Y + v1[2] * Z), at)
def verdict(dot, at):
    if dot == 0: return 0, 1
    return (int(not at >> 1), 1) if dot < 0 else (int(not at & 1), 0)
def exact(a, b, c): return b[0] * (a[1] * c[2] - a[2] * c[1]) + b[1] * (a[2] * c[0] - a[0] * c[2]) + b[2] * (a[0] * c[1] - a[1] * c[0])
one = len(sys.argv) > 4; moved = big = 0
def word(b): return s32(R.getrandbits(b) - (1 << (b - 1)))
def third(p, q, b):
    """a polygon's last vertex: anywhere; the first again; on their line; in the plane through the eye, or a hair off it"""
    k = R.randrange(12 if one else 9)
    if k == 0: return list(p)
    if k == 1: return [s32(2 * y - x) for x, y in zip(p, q)]
    if k == 2: return [R.choice((0x7FFFFFFF, -0x80000000, 0)) for _ in range(3)]
    if k <= 5: i, j, h = R.randrange(-7, 8), R.randrange(-7, 8), R.randrange(3); return [s32((i * x + j * y >> h) + (R.randrange(-1, 2) if k == 5 else 0)) for x, y in zip(p, q)]
    if k > 8: j = R.choice((-1, 1)); return [s32((x + j * y >> 1) + R.randrange(-1, 2)) for x, y in zip(p, q)]          # (as large as they are, no larger)
    return [word(b) for _ in range(3)]
with open(out, 'w') as f:
    v = None; left = 0; b = 10; slow = 0
    for i in range(n):
        if left == 0:                                                                        # a strip (or a lone polygon) begins
            left = R.choice((1, 1, 2, 5, 12, 30)); b = R.choice((6, 10, 14, 17, 20, 24, 25, 28, 32) + (24, 25, 25, 25) * bool(one)); odd = 0; slow = R.randrange(3)
            v = [[word(b) for _ in range(3)] for _ in range(2)]; v.append(third(v[0], v[1], b)); new, sw = 3, 0
            if R.randrange(10) == 0: v = [[x, y, 4096] for x, y, _ in v]
        else: v = [v[1], v[2], third(v[1], v[2], b)]; odd ^= 1; new, sw = 1, odd
        left -= 1
        p = [v[1], v[0], v[2]] if sw else v
        at = R.randrange(4); rej, fac = cull(*p, at)
        if one and any(not -(1 << 24) <= c < 1 << 24 for q in p for c in q):
            n1 = verdict(exact(*p), at); big += 1; moved += n1 != (rej, fac); rej, fac = n1
        dead = int(R.randrange(5) == 0 or slow == 0 and R.randrange(2)); gap = R.choice((0, 0, 0, 0, 3, 12, 30)); job = R.randrange(1, (12, 30, 90)[slow])
        c = [x for q in v[3 - new:] for x in q]; c += [0] * (9 - len(c))
        f.write(f'{new} {sw} ' + ' '.join(f'{x & 0xFFFFFFFF:08x}' for x in c) + f' {at} {dead} {job} {gap} {rej} {fac}\n')
if one: print(f'{big} polygons with a vertex past 25 bits, {moved} verdicts not the 64-bit ones', file=sys.stderr)
