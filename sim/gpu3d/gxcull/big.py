#!/usr/bin/env python3
"""big.py N SEED OUT: polygons for gpu3d_gxcull1's long program, in gen.py's format, with the exact determinant's verdict: every one has a vertex with x, y or w
past 25 bits, signed. Kinds: anywhere; almost edge-on (the third vertex in the plane through the eye, or up to 2, 256 or 65536 units off it); exactly edge-on
(0: a DS draws those from both sides); three corners of a large flat polygon seen from close to its plane, as a floor's. Prints for each kind how many are
exactly 0 and how often melonDS's 64-bit steps, which gpu3d_gxcull takes bit for bit, give another sign (GPU3D.cpp calls its normalization a wild guess)"""
import random, sys
n, seed, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
R = random.Random(seed)
def s32(v): v &= 0xFFFFFFFF; return v - (1 << 32) if v >> 31 else v
def s64(v): v &= (1 << 64) - 1; return v - (1 << 64) if v >> 63 else v
sg = lambda v: (v > 0) - (v < 0)
def melon(v0, v1, v2):
    d0 = [s32(a - b) for a, b in zip(v0, v1)]; d2 = [s32(a - b) for a, b in zip(v2, v1)]
    N = [s64(d0[1] * d2[2] - d0[2] * d2[1]), s64(d0[2] * d2[0] - d0[0] * d2[2]), s64(d0[0] * d2[1] - d0[1] * d2[0])]
    while any(v != s32(v) for v in N): N = [v >> 4 for v in N]
    return sg(s64(sum(a * b for a, b in zip(v1, N))))
def exact(a, b, c): return sg(b[0] * (a[1] * c[2] - a[2] * c[1]) + b[1] * (a[2] * c[0] - a[0] * c[2]) + b[2] * (a[0] * c[1] - a[1] * c[0]))
big = lambda v: any(not -(1 << 24) <= c < 1 << 24 for c in v)
def vert(b): return [R.randrange(-(1 << b - 1), 1 << b - 1) for _ in range(3)]
def poly(kind):
    b = R.choice((26, 26, 27, 28, 30, 32)); s = R.choice((14, 18, 22, 25, b))                    # one vertex at least of b bits, the others of s
    p = [vert(b), vert(s), vert(s)]; R.shuffle(p)
    if kind == 'floor':                                                                      # x across, w away from the eye, y = height w / h + a slope: all in whole units
        h = R.choice((0, 1, 3, 40, 4096)); far = 1 << b - 1; w = [R.randrange(64, 1 << 16), R.randrange(1 << 24, far), R.randrange(64, far)]
        x = [R.randrange(-4 * k, 4 * k + 1) for k in w]; q = R.randrange(-300, 300)
        return [[max(-far, min(far - 1, i)), max(-far, min(far - 1, -h + (q * k >> 12) + (R.randrange(-1, 2)))), k] for i, k in zip(x, w)]
    if kind != 'any':
        i, j, d = R.randrange(-7, 8), R.randrange(-7, 8), R.randrange(1, 9); o = 0 if kind == 'edge-on' else int(kind.split()[1])
        if o == 0: d = 1
        p[2] = [(i * a + j * c) // d + (R.randrange(-o, o + 1) if o else 0) for a, c in zip(p[0], p[1])]
        R.shuffle(p)
    return p
fits = lambda p: all(-(1 << 31) <= c < 1 << 31 for v in p for c in v) and any(map(big, p))
K = [k for k, share in (('any', 4), ('off 2', 1), ('off 256', 1), ('off 65536', 1), ('edge-on', 1), ('floor', 2)) for _ in range(share)]
cnt = {k: [0, 0, 0] for k in K}
with open(out, 'w') as f:
    for _ in range(n):
        k = R.choice(K); p = poly(k)
        while not fits(p): p = poly(k)
        e = exact(*p); c = cnt[k]; c[0] += 1; c[1] += e == 0; c[2] += e != melon(*p); at = R.randrange(4)
        rej, fac = (0, 1) if e == 0 else (int(not at >> 1), 1) if e < 0 else (int(not at & 1), 0)
        f.write('3 0 ' + ' '.join(f'{x & 0xFFFFFFFF:08x}' for v in p for x in v) + f' {at} 0 {R.randrange(1, 60)} {R.choice((0, 0, 3, 30))} {rej} {fac}\n')
print('kind            polygons  exactly 0   melonDS\'s sign another')
for k, c in cnt.items(): print(f'{k:12s} {c[0]:11d} {c[1]:10d} {c[2]:14d} {c[2] / c[0]:7.2%}')
