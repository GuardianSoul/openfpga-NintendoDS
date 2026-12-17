#!/usr/bin/env python3
"""r3cmp.py CORE_SHOTS MEL_SHOTS CAPDIR... -- SPEC...: the rules3d / cap3d fog-check variants on the core.
SPEC is name:capfile:mode:melframe (mode 3d: the capture's pixels with alpha (bit 15) set; all: every pixel).
For each, the core frame with the fewest top-screen pixels off the DS capture (any channel more than 8 off, as
scenes.py) and the core frame closest to melonDS's frame melframe."""
import os, struct, sys

def ppm_top(p):
    d = open(p, 'rb').read(); e = 0
    for _ in range(3): e = d.index(b'\n', e) + 1
    return d[e:e + 256 * 192 * 3]

def cap(p):
    v = struct.unpack('<%dH' % (256 * 192), open(p, 'rb').read())
    rgb = bytearray(256 * 192 * 3)
    for i, x in enumerate(v):
        r, g, b = x & 31, (x >> 5) & 31, (x >> 10) & 31
        rgb[i*3:i*3+3] = bytes(((r << 3) | (r >> 2), (g << 3) | (g >> 2), (b << 3) | (b >> 2)))
    return rgb, [x >> 15 for x in v]

def diff(a, b, mask=None):
    n = 0
    for i in range(256 * 192):
        if mask is not None and not mask[i]: continue
        j = i * 3
        if max(abs(a[j] - b[j]), abs(a[j+1] - b[j+1]), abs(a[j+2] - b[j+2])) > 8: n += 1
    return n

core, mel = sys.argv[1], sys.argv[2]
i = sys.argv.index('--')
capdirs, specs = sys.argv[3:i], sys.argv[i+1:]
cf = sorted(f for f in os.listdir(core) if f.endswith('.ppm'))
ctop = {f: ppm_top(os.path.join(core, f)) for f in cf}
bad = 0
for s in specs:
    name, cfile, mode, mf = s.split(':')
    cp = next((os.path.join(d, cfile) for d in capdirs if os.path.exists(os.path.join(d, cfile))), None)
    rgb, a = cap(cp)
    best = min(((diff(ctop[f], rgb, a if mode == '3d' else None), f) for f in cf))
    m = ppm_top(os.path.join(mel, 'f%06d.ppm' % int(mf)))
    bm = min(((diff(ctop[f], m), f) for f in cf))
    bad += best[0] + bm[0]
    print(f'{name:26s} DS {cfile:36s} best core {best[1]} differing px {best[0]:6d} | melonDS f{int(mf):06d}: best core {bm[1]} differing px {bm[0]}')
print('PASS' if bad == 0 else 'FAIL')
