#!/usr/bin/env python3
"""Per-command geometry streams as census GX traces (NDSGX001) for tb_geom: each frame repeats one command class N
times (no polygons unless the class is a polygon one), so --dstime (the DS: melonDS's exact command timing, hwref
R205 within a cycle) and --trace --fstat (our engine) give the cost of that command, a flush divided by N.

    sim/gpu3d/gxcmd_gen.py OUTDIR [N]

Matrix commands run in mode 2 (position and vector, as games' model transforms); the lit rows enable 1 or 4 lights.
gxmax_gen.py has the DS-maximum mixes (6,144 vertices); this file the single classes.
"""
import os, struct, sys
out = sys.argv[1]
N = int(sys.argv[2]) if len(sys.argv) > 2 else 1536
os.makedirs(out, exist_ok=True)
def f16(x): return int(round(x * 4096)) & 0xFFFF
def trace(name, body):
    b = bytearray(b'NDSGX001')
    b += b'V' + struct.pack('<I', 0) + bytes(9)
    for sz in (0x20000, 0x20000, 0x20000, 0x20000, 0x10000, 0x4000, 0x4000, 0x8000, 0x4000): b += bytes(sz)
    def C(c, p=0): b.extend(b'C' + struct.pack('<BI', c, p & 0xFFFFFFFF))
    def F(frame):
        b.extend(b'F' + struct.pack('<IIIII', frame, 0, 0, 0, 0) + b'\0' + bytes(64 + 16) + struct.pack('<II', 0, 0)
                 + bytes(32) + struct.pack('<II', 0x3F000000 | (31 << 16), 0x7FFF))
    for fr in range(3):                          # three frames: the first is the setup, the next two are timed
        C(0x10, 0); C(0x15); C(0x10, 2); C(0x15); C(0x60, 0xBFFF0000)
        body(C)
        C(0x50, 0); F(2 * fr + 1)
    open(os.path.join(out, name + '.gx.bin'), 'wb').write(b)

ROT = [0x0FFF, 0x0040, 0, 0, -0x0040, 0x0FFF, 0, 0, 0, 0, 0x1000, 0, 0x10, 0x20, 0, 0x1000]   # near-identity 4x4
def mtx(cmd, nparams):
    def body(C):
        for i in range(N):
            if cmd in (0x18, 0x16): vals = ROT
            elif cmd in (0x19, 0x17): vals = ROT[0:3] + ROT[4:7] + ROT[8:11] + ROT[12:15]
            elif cmd == 0x1A: vals = ROT[0:3] + ROT[4:7] + ROT[8:11]
            elif cmd == 0x1B: vals = [0x1000, 0x1000, 0x1000]
            else: vals = [0x10, 0x10, 0]
            for k in range(nparams): C(cmd, vals[k])
    return body
def pushpop(C):
    for i in range(N // 2): C(0x11); C(0x12, 1)
def lights(n):
    def body(C):
        for l in range(n):
            C(0x32, (0x1FF) | (0x100 << 10) | (0x200 << 20) | (l << 30)); C(0x33, 0x7FFF | (l << 30))
        C(0x30, 0x7FFF | (0x4210 << 16)); C(0x31, 0)
        C(0x29, 0x001F00C0 | ((1 << n) - 1))
        for i in range(N): C(0x21, ((i * 13) & 0x1FF) | (0x1FF << 10) | (0x100 << 20))
    return body
def texcoord(mode):
    def body(C):
        C(0x2A, (mode << 30) | (3 << 20) | (3 << 23) | (7 << 26))  # 64x64 direct colour, transform mode
        for i in range(N): C(0x22, ((i * 16) & 0x3FF) | (((i * 8) & 0x3FF) << 16))
    return body
def colour(C):
    for i in range(N): C(0x20, (i * 37) & 0x7FFF)
def tests(cmd):
    def body(C):
        for i in range(N):
            if cmd == 0x70: C(0x70, f16(-0.1) | (f16(-0.1) << 16)); C(0x70, f16(-0.6) | (f16(0.2) << 16)); C(0x70, f16(0.2) | (f16(0.2) << 16))
            elif cmd == 0x71: C(0x71, f16(0.1) | (f16(0.1) << 16)); C(0x71, f16(-0.5))
            else: C(0x72, 0x1FF | (0x100 << 10) | (0x80 << 20))
    return body
def vtx_list(prim, nv):
    # prim 0 triangles, 1 quads, 2 triangle strip, 3 quad strip; nv vertices in all (no clipping, all visible)
    def body(C):
        C(0x29, 0x001F00C0); C(0x40, prim)
        for i in range(nv):
            col, row = i // 2, i % 2
            if prim in (2, 3):   # strips: zig-zag along x, restarted every 64 vertices
                x = -0.9 + ((i % 64) // 2) * 0.05; y = -0.9 + ((i // 64) % 30) * 0.06 + (0.04 if i % 2 else 0)
                if i % 64 == 0 and i: C(0x41); C(0x40, prim)
            else:
                k = i % (3 if prim == 0 else 4); p = i // (3 if prim == 0 else 4)
                x0 = -0.9 + (p % 32) * 0.056; y0 = -0.9 + ((p // 32) % 32) * 0.056; d = 0.04
                x, y = [(x0, y0), (x0, y0 + d), (x0 + d, y0 + d), (x0 + d, y0)][k]
            C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(-0.5))
        C(0x41)
    return body
rows = [
    ('cmd_mtx_mult4x4', mtx(0x18, 16)), ('cmd_mtx_mult4x3', mtx(0x19, 12)), ('cmd_mtx_mult3x3', mtx(0x1A, 9)),
    ('cmd_mtx_load4x4', mtx(0x16, 16)), ('cmd_mtx_load4x3', mtx(0x17, 12)), ('cmd_mtx_scale', mtx(0x1B, 3)),
    ('cmd_mtx_trans', mtx(0x1C, 3)), ('cmd_pushpop', pushpop),
    ('cmd_normal_l1', lights(1)), ('cmd_normal_l4', lights(4)),
    ('cmd_texcoord_m1', texcoord(1)), ('cmd_texcoord_m0', texcoord(0)), ('cmd_color', colour),
    ('cmd_box_test', tests(0x70)), ('cmd_pos_test', tests(0x71)), ('cmd_vec_test', tests(0x72)),
    ('cmd_vtx_tris', vtx_list(0, 3 * N)), ('cmd_vtx_quads', vtx_list(1, 4 * N)),
    ('cmd_vtx_tristrip', vtx_list(2, 2048)), ('cmd_vtx_quadstrip', vtx_list(3, 4096)),   # (<= 2,048 polygons)
]

def simple(cmd, nparams, val):
    def body(C):
        for i in range(N):
            if nparams == 0: C(cmd)
            for k in range(nparams): C(cmd, val(i, k))
    return body
def vtx_fmt(cmd, nw):
    # separate quads, the vertex in format cmd (VTX_10 / XY / XZ / YZ / DIFF after a VTX_16 start)
    def body(C):
        C(0x29, 0x001F00C0); C(0x40, 1)
        for p in range(N):
            x0 = -0.9 + (p % 32) * 0.056; y0 = -0.9 + ((p // 32) % 32) * 0.056
            C(0x23, f16(x0) | (f16(y0) << 16)); C(0x23, f16(-0.5))
            for k in range(3):
                if cmd == 0x28: C(0x28, (0x20 if k != 1 else 0) | ((0x20 if k != 2 else 0) << 10))
                elif cmd == 0x24: C(0x24, (int(round((x0 + 0.04 * (k > 0)) * 64)) & 0x3FF) | ((int(round((y0 + 0.04 * (k < 2)) * 64)) & 0x3FF) << 10) | ((int(round(-0.5 * 64)) & 0x3FF) << 20))
                elif cmd == 0x25: C(0x25, f16(x0 + 0.04 * (k > 0)) | (f16(y0 + 0.04 * (k < 2)) << 16))
                elif cmd == 0x26: C(0x26, f16(x0 + 0.04 * (k > 0)) | (f16(-0.5) << 16))
                else: C(0x27, f16(y0 + 0.04 * (k < 2)) | (f16(-0.5) << 16))
        C(0x41)
    return body
rows += [
    ('cmd_store', simple(0x13, 1, lambda i, k: i % 31)), ('cmd_restore', simple(0x14, 1, lambda i, k: i % 31)),
    ('cmd_mtx_mode', simple(0x10, 1, lambda i, k: 2 if i % 2 else 1)), ('cmd_identity', simple(0x15, 0, None)),
    ('cmd_polyattr', simple(0x29, 1, lambda i, k: 0x001F00C0)), ('cmd_teximage', simple(0x2A, 1, lambda i, k: (3 << 20) | (3 << 23) | (7 << 26))),
    ('cmd_difamb', simple(0x30, 1, lambda i, k: 0x7FFF | (0x4210 << 16))), ('cmd_beginend', None),
    ('cmd_vtx_q10', vtx_fmt(0x24, 1)), ('cmd_vtx_qxy', vtx_fmt(0x25, 1)), ('cmd_vtx_qxz', vtx_fmt(0x26, 1)),
    ('cmd_vtx_qyz', vtx_fmt(0x27, 1)), ('cmd_vtx_qdiff', vtx_fmt(0x28, 1)), ('cmd_empty', lambda C: None),
]
def beginend(C):
    for i in range(N): C(0x40, 1); C(0x41)
rows = [(n, beginend if n == 'cmd_beginend' else b) for n, b in rows]
for name, body in rows: trace(name, body)
print(f'{len(rows)} traces, N {N}')
