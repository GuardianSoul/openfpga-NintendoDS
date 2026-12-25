#!/usr/bin/env python3
"""The DS's polygon and vertex RAM limits (R218; hwref gxcount run 16) as census GX traces for tb_geom --counts.

    sim/gpu3d/gxcount_gen.py OUTDIR            writes cnt_*.gx.bin and cnt_ds.txt (name, DS polygons, vertices, overflow flag)
"""
import os, struct, sys
def f16(x): return int(round(x * 4096)) & 0xFFFF
def trace(path, body):
    b = bytearray(b'NDSGX001')
    b += b'V' + struct.pack('<I', 0) + bytes(9)
    for sz in (0x20000, 0x20000, 0x20000, 0x20000, 0x10000, 0x4000, 0x4000, 0x8000, 0x4000): b += bytes(sz)
    def C(c, p=0): b.extend(b'C' + struct.pack('<BI', c, p & 0xFFFFFFFF))
    for fr in range(2):
        C(0x10, 0); C(0x15); C(0x10, 2); C(0x15); C(0x60, 0xBFFF0000); C(0x29, 0x001F00C0)
        body(C)
        C(0x50, 0)
        b.extend(b'F' + struct.pack('<IIIII', 2 * fr + 1, 0, 0, 0, 0) + b'\0' + bytes(64 + 16) + struct.pack('<II', 0, 0)
                 + bytes(32) + struct.pack('<II', 0x3F000000 | (31 << 16), 0x7FFF))
    open(path, 'wb').write(b)
def V(C, x, y): C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(-0.5))
def tris(n, clip=False):
    def body(C):
        C(0x40, 0)
        for i in range(n):
            x, y, d = -0.9 + (i % 32) * 0.05, -0.9 + (i // 32 % 64) * 0.025, 0.04
            if clip: x, d = 0.98, 0.04                                      # its third vertex right of the screen
            V(C, x, y); V(C, x, y + d); V(C, x + d, y + d) if not clip else V(C, x + d, y + d / 2)
    return body
def strip(n, clip=False):
    def body(C):
        C(0x40, 2)
        for i in range(n + 2):                                              # odd vertices to the right (clip: off the screen)
            V(C, (0.5 if not i & 1 else 1.5 if clip else 0.6), -0.9 + (i % 512) * 0.0025)
    return body
CASES = (('tri2047', tris(2047), 2047, 6141, 0), ('tri2048', tris(2048), 2048, 6144, 1), ('tri2049', tris(2049), 2049, 6147, 1),
         ('tric1536', tris(1536, True), 1536, 6144, 0), ('tric1537', tris(1537, True), 1537, 6148, 1),
         ('strip2048', strip(2048), 2048, 2050, 1), ('strip2050', strip(2050), 2050, 2052, 1),
         ('stripc2048', strip(2048, True), 2048, 7168, 1))
if __name__ == '__main__':
    out = sys.argv[1]; os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, 'cnt_ds.txt'), 'w') as f:
        for name, body, p, v, o in CASES:
            trace(os.path.join(out, f'cnt_{name}.gx.bin'), body); f.write(f'cnt_{name} {p} {v} {o}\n')
