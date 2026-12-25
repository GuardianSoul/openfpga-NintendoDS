#!/usr/bin/env python3
"""sim/pocket_ds/cmp_halves.py RUN_DIR REF_DIR [FIRST]   each screen of each picture of a run against every picture of a reference run
(256 x 384 .ppm, f000 ...): the reference frame that equals it, or the nearest one with its differing pixels and rows. A faster core
shows the two screens' steps in other pairs and under other frame numbers, so whole pictures of the same number do not compare."""
import sys, glob, os
def load(d):
    r = {}
    for p in sorted(glob.glob(d + '/f*.ppm')):
        b = open(p, 'rb').read()[-256 * 384 * 3:]; n = int(os.path.basename(p)[1:4]); r[n] = (b[:len(b) // 2], b[len(b) // 2:])
    return r
def diff(x, y):
    if x == y: return 0, None
    px = [i // 3 for i in range(0, len(x), 3) if x[i:i + 3] != y[i:i + 3]]
    return len(px), (px[0] // 256, px[-1] // 256)
A, B = load(sys.argv[1]), load(sys.argv[2]); first = int(sys.argv[3]) if len(sys.argv) > 3 else 0
bad = 0
for n in sorted(A):
    if n < first: continue
    o = []
    for h, name in ((0, 'top'), (1, 'bottom')):
        eq = [m for m in B if m >= first - 1 and B[m][h] == A[n][h]]
        if eq: o.append(f'{name} = {min(eq, key=lambda m: abs(m - n)):3d}')
        else:
            c = min((diff(A[n][h], B[m][h]) + (m,) for m in B if m >= first - 1 and abs(m - n) <= 8), key=lambda t: t[0]); bad += 1
            o.append(f'{name} nearest {c[2]}: {c[0]} px, rows {c[1][0]}-{c[1][1]}')
    print(f'f{n:03d}  ' + '   '.join(o))
print(f'{bad} screens without an equal in the reference')
