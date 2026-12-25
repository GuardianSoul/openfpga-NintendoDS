#!/usr/bin/env python3
"""sweep.py BENCH...: which ordinary polygons meet the clock behind the lighting unit's end (gpu3d_gxeng cl_ok). Triangles, quads, strips with one NORMAL
for all vertices or one a polygon, 0 to 4 lights, the vertex commands and the commands before a vertex: a list of 24 alike a frame; prints the
shapes a bench gets wrong (records against melonDS, and the finish unit's own check)."""
import struct, subprocess, sys, os, tempfile
ONE = 0x1000; P = tempfile.mktemp(suffix='.gx.bin')
def stream(t, nl, vc, pre, per, gap):
    b = bytearray(b'NDSGX001'); b += b'V' + struct.pack('<I', 0) + bytes(9)
    for sz in (0x20000, 0x20000, 0x20000, 0x20000, 0x10000, 0x4000, 0x4000, 0x8000, 0x4000): b.extend(bytes(sz))
    def C(c, *ps):
        for p in ps or (0,): b.extend(b'C' + struct.pack('<BI', c, p & 0xFFFFFFFF))
    C(0x10, 0); C(0x15); C(0x10, 2); C(0x15); C(0x60, 0xBFFF0000); C(0x30, 0x2D4B8C63); C(0x31, 0x18C61084)
    for l in range(4): C(0x32, l << 30 | 0x0A3B1200 + l * 0x51234); C(0x33, l << 30 | 0x5A5A >> l)
    C(0x29, 0x001F00C0 | (1 << nl) - 1); C(0x2A, 1 << 30 | 3 << 20 | 3 << 23 | 7 << 26)
    for i in range(24):
        C(0x40, t); n = (3, 4, 6, 6)[t]
        for v in range(n):
            if v % per == 0: C(0x21, 0x11111111 * (i + 3 * v + 1) & 0x3FFFFFFF)
            if pre: C(0x22, 0x00100020 * (v + 1))
            for _ in range(gap): C(0x00)
            x, y, z = (v & 1) * 0x600 - 0x300 + 16 * i, (v >> 1) * 0x400 - 0x500, 0x100 * v
            if t == 1: x, y = ((-0x400, -0x400), (-0x400, 0x400), (0x400, 0x400), (0x400, -0x400))[v]
            if vc == 0x23: C(0x23, (x & 0xFFFF) | (y & 0xFFFF) << 16, z)
            elif vc == 0x24: C(0x24, (x >> 6 & 0x3FF) | (y >> 6 & 0x3FF) << 10 | (z >> 6 & 0x3FF) << 20)
            else: C(0x25, (x & 0xFFFF) | (y & 0xFFFF) << 16)
        C(0x41)
    C(0x50, 0)
    b.extend(b'F' + struct.pack('<IIIII', 1, 0, 0, 0, 0) + b'\0' + bytes(80) + struct.pack('<II', 0, 0) + bytes(32) + struct.pack('<II', 0x3F000000 | (31 << 16), 0x7FFF))
    open(P, 'wb').write(b)
bad = {b: [] for b in sys.argv[1:]}; n = 0
for t in range(4):
    for nl in (int(x) for x in os.environ.get("NL", "0 1 2 3 4").split()):
        for vc in (0x23, 0x24, 0x25):
            for pre in (0, 1):
                for per in (3, 4, 6):
                    if per > (3, 4, 6, 6)[t]: continue
                    for gap in (0, 1):
                        stream(t, nl, vc, pre, per, gap); n += 1
                        for b in bad:
                            o = subprocess.run(['nice', '-n', '10', b, '+verilator+error+limit+100000', '--trace', P, '--frames', '1'], capture_output=True, text=True); o = o.stdout + o.stderr
                            if 'DIFFER' in o or '%Error' in o: bad[b].append((('triangle', 'quad', 'strip', 'quad strip')[t], f'{nl} lights', f'{vc:02X}', 'TEXCOORD' * pre, f'a NORMAL for {per}', f'{gap} NOP', 'DIFFER' in o))
os.unlink(P)
for b in bad:
    print(f'{b}: {n} shapes, {len(bad[b])} wrong')
    for x in bad[b][:40]: print('  ', *x)
