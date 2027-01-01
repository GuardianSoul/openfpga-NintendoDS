#!/usr/bin/env python3
"""Directed census GX trace (NDSGX001) for Fill Screen (gpu3d_gxeng FILL): which projections count as a perspective.
The rule: element 3, 7 or 11 of the projection is not 0, over all 32 bits. Every frame has one projection whose only
such element is a chosen value (a multiple of 16.0 has 16 low bits of 0: GXENG_FILLP_MUT), or none at all with
element 15 set (orthographic), made in one of the ways a game can make it: a load, a load of the 4x3 form, a
multiply, the projection stack's pop, IDENTITY. Then quads in and across the view, a BOX_TEST and reads of the clip
matrix. Run with tb_geom --trace F --frames N --fill 2 --mread 1 (N is printed).

    sim/gpu3d/gxfill_gen.py OUTDIR
"""
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location('gxdir', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'gxdir_gen.py'))
src = open(spec.origin).read().split('\n    # a perspective-like projection')[0]      # (its trace writer alone)
ns = {'__file__': spec.origin}; exec(compile(src, spec.origin, 'exec'), ns)
T, fx, f16 = ns['T'], ns['fx'], ns['f16']
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
t = T(); C = t.C
ONE = 0x1000


def proj(e, v):
    m = [fx(0.75), 0, 0, 0, 0, fx(1.0), 0, 0, 0, 0, fx(-0.5), 0, fx(0.05), fx(-0.03), fx(0.1), fx(2.0)]
    if e is not None: m[e] = v & 0xFFFFFFFF
    return m


def load44(m):
    C(0x16, m[0])
    for v in m[1:]: C(0x16, v)


def body(k):
    C(0x10, 1 + (k & 1)); C(0x15)
    C(0x1B, fx(1.0)); C(0x1B, fx(0.9)); C(0x1B, fx(1.0))
    C(0x29, 0x001F00C0)
    for i in range(6):
        C(0x20, 0x7FFF - 97 * i); C(0x40, 1)
        s, o = (0.05, 0.01 * i) if i < 4 else (3.0, 0.02 * i)                    # (the last two cross the view's sides)
        for x, y in ((-s, -s), (s, -s), (s, s), (-s, s)):
            C(0x23, f16(x + o) | f16(y + 0.5 * o) << 16); C(0x23, f16(0.02 * i))
        C(0x41)
    C(0x70, f16(-0.02) | f16(1.2 + 0.05 * (k % 9)) << 16); C(0x70, f16(-0.02) | f16(0.04) << 16); C(0x70, f16(0.4) | f16(0.04) << 16)
    for a in range(0, 64, 4): t.R(0x04000640 + a)
    t.F()


C(0x60, 0xBFFF0000)
k = 0
VAL = (0x10000, -0x10000, 0x20000, 0x40000, 1, -1, 0x1000, -0x1000, 0x18000)
for e, v in [(e, v) for e in (3, 7, 11) for v in VAL] + [(None, 0), (15, 0x10000), (15, 0x1000)]:
    for way in range(4):
        C(0x10, 0)
        if way == 0: load44(proj(e, v))
        elif way == 1:                                                           # orthographic, then a multiply
            C(0x15); load = proj(e, v); C(0x18, load[0]); [C(0x18, x) for x in load[1:]]
        elif way == 2:                                                           # pushed, replaced, popped
            load44(proj(e, v)); C(0x11); C(0x15); C(0x12, 1)
        else:                                                                    # the perspective, then none: 4x3 or IDENTITY
            load44(proj(e, v))
            if k & 4: C(0x15)
            else: [C(0x17, x) for x in (fx(0.75), 0, 0, 0, ONE, 0, 0, 0, fx(-0.5), 0, 0, 0)]
        body(k); k += 1
t.save('gxfill')
print('gxfill:', t.fr, 'frames')
