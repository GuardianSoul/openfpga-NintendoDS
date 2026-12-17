#!/usr/bin/env python3
# lim3d_scn.py OUTDIR: the DS-limit raster loads as G3DSCN01 bench scenes, untextured opaque, each polygon nearer:
#   hwref lim3d v1 (docs/hw-reference.md "DS lim3d v1"): N quads 4 px wide on lines 0-7, the i-th at x = 5i mod 248
#   hwref load3d v4 run 44: N quads S px wide over the frame as parallelograms (edges sloped 32 px over the frame)
#   and as two triangles each
import struct, sys, os
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
def head():
    b = bytearray(b'G3DSCN01')
    b += struct.pack('<6I', 0, 0, 0x3F000000 | (31 << 16), 0x7FFF, 0, 0)
    b += bytes(64 + 16 + 32)
    b += bytes(512 * 1024) + bytes(128 * 1024)
    return b
def poly(b, i, n, vs):
    z = 0xE00000 - (i * 0x1C00000 // max(n, 1)) // 2
    attr = (31 << 16) | ((i & 63) << 24)
    b += struct.pack('<IIIIBB', len(vs), attr, 0, 0, 1, 0)
    for (x, y) in vs:
        b += struct.pack('<iiIIiiihh', x, y, z, 0x1000, 400, 300, 200, 0, 0)
def lim3d(n, y0=0, h=8):
    b = head(); polys = []
    for i in range(n):
        x = (5 * i) % 248
        polys.append([(x, y0), (x, y0 + h), (x + 4, y0 + h), (x + 4, y0)])
    b += struct.pack('<I', len(polys))
    for i, vs in enumerate(polys): poly(b, i, len(polys), vs)
    return b
def shape(n, s, kind):
    b = head(); polys = []
    x0, x1 = 128 - s // 2, 128 - s // 2 + s
    for i in range(n):
        if kind == 'par':     # top edge at x0..x1, bottom 32 px right
            polys.append([(x0, 0), (x0 + 32, 192), (x1 + 32, 192), (x1, 0)])
        else:                 # two triangles
            polys.append([(x0, 0), (x0, 192), (x1, 192)]); polys.append([(x0, 0), (x1, 192), (x1, 0)])
    b += struct.pack('<I', len(polys))
    for i, vs in enumerate(polys): poly(b, i, len(polys), vs)
    return b
for n in (128, 256, 512, 1024, 1280, 1536):
    open(f'{out}/lim_n{n:04d}_s004.scn', 'wb').write(lim3d(n))
for n, s in ((4, 192), (16, 96), (4, 160), (16, 80)):
    open(f'{out}/par_n{n:04d}_s{s:03d}.scn', 'wb').write(shape(n, s, 'par'))
for n, s in ((4, 192), (16, 96), (48, 96), (56, 112)):
    open(f'{out}/tri_n{n:04d}_s{s:03d}.scn', 'wb').write(shape(n, s, 'tri'))
