#!/usr/bin/env python3
"""stress3d's geo / clip scenes (sw/hwref/stress3d, v3) as census GX traces (NDSGX001) for tb_geom, plus one-plane
variants, so the clipper's cost per case can be read with --prof-dump (plan-next §21).

    sim/gpu3d/clip_gen.py OUTDIR [N]

Each frame: lit triangles 6 px on a side (NORMAL, one light, COLOR), identity matrices, viewport 0,0-255,191.
geo: all inside. clip2 (stress3d's clip): every odd triangle at a corner (two planes). clipR: every odd one across
the right edge only (one plane). clipL: across the left edge only.
"""
import os, struct, sys
out = sys.argv[1]
N = int(sys.argv[2]) if len(sys.argv) > 2 else 512
os.makedirs(out, exist_ok=True)
F1 = 4096
def trace(name, body):
    b = bytearray(b'NDSGX001')
    b += b'V' + struct.pack('<I', 0) + bytes(9)
    for sz in (0x20000, 0x20000, 0x20000, 0x20000, 0x10000, 0x4000, 0x4000, 0x8000, 0x4000): b += bytes(sz)
    def C(c, p=0): b.extend(b'C' + struct.pack('<BI', c, p & 0xFFFFFFFF))
    def F(frame):
        b.extend(b'F' + struct.pack('<IIIII', frame, 0, 0, 0, 0) + b'\0' + bytes(64 + 16) + struct.pack('<II', 0, 0)
                 + bytes(32) + struct.pack('<II', 0x3F000000 | (31 << 16), 0x7FFF))
    for fr in range(3):
        C(0x10, 0); C(0x15); C(0x10, 2); C(0x15); C(0x60, 0xBFFF0000)
        body(C)
        C(0x50, 0); F(2 * fr + 1)
    open(os.path.join(out, name + '.gx.bin'), 'wb').write(b)
def fdiv(a, b): return a // b if a >= 0 else -((-a + b - 1) // b)
def field(kind):
    def body(C):
        C(0x30, 0x7FFF | (0x2108 << 16)); C(0x31, 0x2108); C(0x32, 0x1FF << 20); C(0x33, 0x7FFF)
        C(0x40, 0)
        for i in range(N):
            x, y = (13 * i) % 250, (7 * i) % 186
            if kind != 'geo' and (i & 1):
                if kind == 'clip2': x = -4 if (i & 2) else 252; y = -3 if (i & 4) else 189
                elif kind == 'clipR': x = 252
                elif kind == 'clipL': x = -4
            z = 0xE00 - (i * 0x1C00) // (N + 1)
            C(0x29, 1 | (3 << 6) | (31 << 16) | ((i & 63) << 24))
            C(0x21, 0x1FF << 20); C(0x20, (i * 37) & 0x7FFF)
            for px, py in ((x, y), (x, y + 6), (x + 6, y + 6)):
                vx, vy = int((px - 128) * F1 / 128), fdiv((96 - py) * F1, 96)   # stress3d's vtx()
                C(0x23, (vx & 0xFFFF) | ((vy & 0xFFFF) << 16)); C(0x23, z & 0xFFFF)
        C(0x41)
    return body
for k in ('geo', 'clip2', 'clipR', 'clipL'): trace(f'{k}{N}', field(k))


def edge(C):
    """vertices exactly on the planes (the inside end of a cut edge at num == den: gxasm CLIPQ's SGQE), and box tests
    with corners far outside several planes (more new vertices than the pool has groups: SGQO)"""
    import random
    r = random.Random(7)
    C(0x30, 0x7FFF | (0x2108 << 16)); C(0x31, 0x2108); C(0x32, 0x1FF << 20); C(0x33, 0x7FFF)
    on = (-F1, F1, F1 // 2, 0, 1234, -777)
    far = (-3 * F1, 2 * F1, F1 + 1, -F1 - 1, 5000, -7000)
    for i in range(N):
        n = 3 + (i & 1)
        C(0x29, 1 | (3 << 6) | (31 << 16) | ((i & 63) << 24)); C(0x40, n - 3)
        C(0x21, 0x1FF << 20)
        for k in range(n):
            C(0x20, r.getrandbits(15)); C(0x22, r.getrandbits(32))
            p = on if (k + i) % 3 else far
            x, y, z = r.choice(p), r.choice(p), r.choice(on[:4] if i & 4 else (0, 500, -500))
            C(0x23, (x & 0xFFFF) | ((y & 0xFFFF) << 16)); C(0x23, z & 0xFFFF)
        C(0x41)
        if i % 2:
            C(0x11)
            # a shear and a scale, so a face's corners leave by several planes
            # (and w from all three coordinates: corners behind the eye)
            for v in [r.randrange(-3 * F1, 3 * F1) for _ in range(16)]: C(0x18, v)
            o = [r.randrange(-F1, F1) for _ in range(3)]; d = [r.randrange(F1, 7 * F1) for _ in range(3)]
            C(0x70, (o[0] & 0xFFFF) | ((o[1] & 0xFFFF) << 16)); C(0x70, (o[2] & 0xFFFF) | (d[0] << 16)); C(0x70, d[1] | (d[2] << 16))
            C(0x12, 1)


trace(f'edge{N}', edge)
print('traces', N)
