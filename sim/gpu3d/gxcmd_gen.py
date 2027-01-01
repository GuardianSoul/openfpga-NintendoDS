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
    C.W = lambda a, v: b.extend(b'W' + struct.pack('<II', a, v & 0xFFFFFFFF))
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
def tri_after(pre, setup=lambda C: None):
    # separate triangles in view, pre(C, i, k) before vertex k of triangle i (a matrix command, a NORMAL): what a command costs with the vertex
    # that waits for it
    def body(C):
        C(0x29, 0x001F00C0); setup(C); C(0x13, 0); C(0x40, 0)
        for p in range(N):
            x0 = -0.9 + (p % 32) * 0.056; y0 = -0.9 + ((p // 32) % 32) * 0.056
            for k, (x, y) in enumerate([(x0, y0), (x0, y0 + 0.04), (x0 + 0.04, y0 + 0.04)]):
                pre(C, p, k); C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(-0.5))
        C(0x41)
    return body
def lset(n):
    def s(C):
        for l in range(n):
            C(0x32, (0x1FF) | (0x100 << 10) | (0x200 << 20) | (l << 30)); C(0x33, 0x7FFF | (l << 30))
        C(0x30, 0x7FFF | (0x4210 << 16)); C(0x31, 0); C(0x29, 0x001F00C0 | ((1 << n) - 1))
    return s
def p_restore(C, i, k):
    if k == 0: C(0x14, 0)
def p_trans(C, i, k):
    if k == 0:
        for v in (0, 0, 0): C(0x1C, v)
def p_normal(C, i, k): C(0x21, ((i * 13 + k) & 0x1FF) | (0x1FF << 10) | (0x100 << 20))
# facing lights (every step of the lighting unit; lset's point away from p_normal's, which it skips most of): a NORMAL a vertex (as the DS's
# tri_nrm_v16_l1/l4), and one a triangle
def lface(n):
    def s(C):
        for l in range(n):
            C(0x32, (l * 8) | (l * 8 << 10) | (0x200 << 20) | (l << 30)); C(0x33, 0x7FFF | (l << 30))
        C(0x30, 0x2108 | (0x1084 << 16)); C(0x31, 0x1084); C(0x29, 0x001F00C0 | ((1 << n) - 1))
    return s
def p_nface(C, i, k): C(0x21, ((i * 13 + k) & 0x1F) | (0x1F0 << 20))
def p_nface1(C, i, k):
    if k == 0: p_nface(C, i, k)
rows += [(f'seq_face{n}_tri', tri_after(p_nface, lface(n))) for n in (1, 2, 4)] + [(f'seq_flat{n}_tri', tri_after(p_nface1, lface(n))) for n in (1, 4)]
rows += [('seq_tri', tri_after(lambda C, i, k: None)), ('seq_restore_tri', tri_after(p_restore)), ('seq_trans_tri', tri_after(p_trans)),
         ('seq_lit1_tri', tri_after(p_normal, lset(1))), ('seq_lit4_tri', tri_after(p_normal, lset(4)))]
# a triangle list with a state command in it (BEGIN, DIF_AMB, SPE_EMI, POLYGON_ATTR): what the command costs where it sits, the
# drain of the vertex front included (the split front stops at it); seq_tri_begin is the own-BEGIN-a-polygon list (Burnout's)
def tri_state(cmds):
    def body(C):
        C(0x29, 0x001F00C0); C(0x13, 0); C(0x40, 0)
        for p in range(N):
            x0 = -0.9 + (p % 32) * 0.056; y0 = -0.9 + ((p // 32) % 32) * 0.056
            for c, v in cmds(p): C(c, v)
            for x, y in [(x0, y0), (x0, y0 + 0.04), (x0 + 0.04, y0 + 0.04)]:
                C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(-0.5))
        C(0x41)
    return body
rows += [('seq_tri_begin', tri_state(lambda p: [(0x41, 0), (0x40, 0)])),
         ('seq_tri_difamb', tri_state(lambda p: [(0x30, (p * 37) & 0x7FFF | (0x4210 << 16))])),
         ('seq_tri_speemi', tri_state(lambda p: [(0x31, (p * 37) & 0x7FFF)])),
         ('seq_tri_polyattr', tri_state(lambda p: [(0x29, 0x001F00C0 | ((p & 1) << 6))]))]
# BEGINs the front takes and those it leaves (gpu3d_gxeng BEGF), against melonDS: triangles and quads switched with polygon jobs still
# queued, the light mask changed by POLYGON_ATTR between BEGINs with lit vertices after them, BEGINs inside an open polygon, strips
def dir_begf(C):
    import random
    rnd = random.Random(7)
    for l in range(4):
        C(0x32, ((l * 97) & 0x1FF) | (((l * 211) & 0x1FF) << 10) | (0x200 << 20) | (l << 30)); C(0x33, (0x1F << (5 * (l % 3))) | (l << 30))
    C(0x30, 0x2108 | (0x1084 << 16)); C(0x31, 0x1084)
    for p in range(N):
        prim = rnd.choice((0, 0, 1, 1, 2, 3)); lit = rnd.random() < 0.5
        C(0x29, 0x001F00C0 | rnd.randrange(16) | (rnd.choice((0, 31, 31, 15)) << 16))
        C(0x40, prim)
        nv = (3 if prim == 0 else 4) * rnd.choice((1, 1, 2)) if prim < 2 else rnd.choice((3, 4, 5, 6))
        if rnd.random() < 0.1: nv -= 1          # a polygon left open: the next BEGIN finds it
        x0 = -0.9 + (p % 32) * 0.056; y0 = -0.9 + ((p // 32) % 32) * 0.056
        for k in range(nv):
            if lit: C(0x21, ((p * 13 + k * 5) & 0x1FF) | (((p * 7) & 0x1FF) << 10) | (0x100 << 20))
            else: C(0x20, (p * 37 + k) & 0x7FFF)
            x = x0 + 0.02 * (k // 2) + 0.01 * (k % 3); y = y0 + 0.04 * (k % 2)
            C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(-0.5 + 0.01 * k))
        if rnd.random() < 0.5: C(0x41)
rows += [('dir_begf', dir_begf)]
# separate triangles and quads, most of them wholly outside one plane (rejected before the cull) between two that are drawn: with the store
# refusing records for long after a header (tb_geom --postall), a slot group comes round twice under one record copy (gpu3d_gxfin's hold, jb)
def dir_rej(C):
    import random
    rnd = random.Random(17)
    C(0x29, 0x001F00C0)
    for p in range(N):
        if p % 24 == 0 or rnd.random() < 0.05: quad = rnd.random() < 0.4; C(0x40, 1 if quad else 0)
        nv = 4 if quad else 3; r = rnd.random()
        dx, dy, dz = (0, 0, 0) if r < 0.35 else rnd.choice(((3, 0, 0), (-3, 0, 0), (0, 3, 0), (0, -3, 0), (0, 0, 3), (0, 0, -3), (3, 3, 0)))
        x0 = -0.9 + (p % 32) * 0.056 + dx; y0 = -0.9 + ((p // 32) % 32) * 0.056 + dy
        for k in range(nv):
            if rnd.random() < 0.7: C(0x20, (p * 37 + k) & 0x7FFF)
            C(0x23, f16(x0 + (0, 0, 0.02, 0.02)[k]) | (f16(y0 + (0, 0.04, 0.04, 0)[k]) << 16)); C(0x23, f16(-0.5 + 0.01 * k + dz))
rows += [('dir_rej', dir_rej)]
# the same with polygons inside the view that are culled for the side they show (POLYGON_ATTR bits 7:6 = 1 or 2, mostly two and more in a row
# behind a drawn one): the cull unit's verdict can end such a job at its first list word (up3mx CULREJ). Now and then a test behind one,
# whose words go into the highest slot groups. Run it with --postall too
def dir_cull(C):
    import random
    rnd = random.Random(23)
    side = 0; quad = False
    for p in range(N):
        if p % 24 == 0 or rnd.random() < 0.05:
            side = rnd.choice((1, 2)); quad = rnd.random() < 0.3; C(0x29, 0x001F0000 | side << 6); C(0x40, 1 if quad else 0)
        nv = 4 if quad else 3; drawn = rnd.random() < 0.3
        x0 = -0.9 + (p % 32) * 0.056; y0 = -0.9 + ((p // 32) % 32) * 0.056
        o = range(nv) if drawn == (side == 1) else range(nv - 1, -1, -1)     # (upwards first: clockwise, the back, drawn with bit 6)
        for k in o:
            if rnd.random() < 0.3: C(0x20, (p * 37 + k) & 0x7FFF)
            C(0x23, f16(x0 + (0, 0, 0.02, 0.02)[k]) | (f16(y0 + (0, 0.04, 0.04, 0)[k]) << 16)); C(0x23, f16(-0.5 + 0.01 * k))
        r = rnd.random()
        if r < 0.03: [C(0x70, v) for v in (0, 0, f16(0.25) | f16(0.25) << 16)]
        elif r < 0.06: C(0x71, f16(0.1) | f16(0.2) << 16); C(0x71, f16(0.3))
        elif r < 0.08: C(0x72, 0x1F0 << 20)
rows += [('dir_cull', dir_cull)]
# the same with polygons left unfinished before a BEGIN, whose handler frees every slot group without a job
def dir_begu(C):
    import random
    rnd = random.Random(19)
    C(0x29, 0x001F00C0)
    for p in range(N):
        prim = rnd.choice((0, 0, 1, 1, 2, 3)); C(0x40, prim)
        nv = (3 if prim == 0 else 4) * rnd.choice((1, 1, 2)) if prim < 2 else rnd.choice((3, 4, 5, 6))
        if rnd.random() < 0.45: nv += rnd.choice((1, 1, 2, -1))       # one or two vertices of the next, or one short
        dx = 0 if rnd.random() < 0.75 else 3
        x0 = -0.9 + (p % 32) * 0.056 + dx; y0 = -0.9 + ((p // 32) % 32) * 0.056
        for k in range(nv):
            if rnd.random() < 0.5: C(0x20, (p * 37 + k) & 0x7FFF)
            C(0x23, f16(x0 + 0.02 * (k // 2) + 0.01 * (k % 3)) | (f16(y0 + 0.04 * (k % 2)) << 16)); C(0x23, f16(-0.5 + 0.01 * k))
        if rnd.random() < 0.3: C(0x41)
rows += [('dir_begu', dir_begu)]
# the finish unit's early phase 0 (gpu3d_gxfu EP) against melonDS: VIEWPORT changed inside an open polygon (its finished vertices
# are redone with the new one), texture coordinates from the vertex (mode 3: the microcode writes the vertex, which then
# waits for its polygon's phase 0), clip-matrix changes between vertices, lit and coloured vertices, strips and separate
# polygons, some partly off screen (clipped) or behind (culled), polygons left open
def dir_ep(C):
    import random
    rnd = random.Random(11)
    for l in range(2):
        C(0x32, ((l * 97) & 0x1FF) | (((l * 211) & 0x1FF) << 10) | (0x200 << 20) | (l << 30)); C(0x33, (0x1F << (5 * l)) | (l << 30))
    C(0x30, 0x2108 | (0x1084 << 16)); C(0x31, 0x1084)
    C(0x10, 3); C(0x16, 0x1000)
    for v in [0, 0, 0, 0, 0x1000, 0, 0, 0, 0, 0, 0x1000, 0, 0x100, 0x80, 0, 0x1000][1:]: C(0x16, v)
    C(0x10, 2)
    vp = 0xBFFF0000
    for p in range(N):
        prim = rnd.choice((0, 0, 1, 1, 2, 3)); lit = rnd.random() < 0.3
        C(0x29, 0x001F00C0 | (3 if lit else 0))
        C(0x40, prim)
        nv = (3 if prim == 0 else 4) * rnd.choice((1, 1, 2)) if prim < 2 else rnd.choice((3, 4, 5, 6, 8))
        if rnd.random() < 0.08: nv -= 1
        x0 = -0.95 + (p % 24) * 0.08; y0 = -0.95 + ((p // 24) % 24) * 0.08; far = rnd.random() < 0.1
        for k in range(nv):
            r = rnd.random()
            if r < 0.10: vp = rnd.choice((0xBFFF0000, 0xBFFF0000, 0xB7F70808, 0xBFFF0010, 0x9F7F2010)); C(0x60, vp)
            elif r < 0.16: C(0x2A, (3 << 30) | (3 << 20) | (3 << 23) | (7 << 26)); C(0x22, ((k * 16) & 0x3FF) | ((p * 8 & 0x3FF) << 16))
            elif r < 0.22: C(0x2A, (rnd.choice((0, 1)) << 30) | (3 << 20) | (3 << 23) | (7 << 26)); C(0x22, ((k * 16) & 0x3FF) | ((p * 8 & 0x3FF) << 16))
            elif r < 0.26: C(0x1C, rnd.randrange(-0x80, 0x80) & 0xFFFFFFFF); C(0x1C, rnd.randrange(-0x80, 0x80) & 0xFFFFFFFF); C(0x1C, 0)
            if lit: C(0x21, ((p * 13 + k * 5) & 0x1FF) | (((p * 7) & 0x1FF) << 10) | (0x100 << 20))
            elif rnd.random() < 0.5: C(0x20, (p * 37 + k) & 0x7FFF)
            x = x0 + 0.03 * (k // 2) + 0.01 * (k % 3); y = y0 + 0.05 * (k % 2)
            if far: x *= 3.0
            C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(-0.5 + 0.01 * k) if rnd.random() < 0.97 else f16(0.6))
        if rnd.random() < 0.6: C(0x41)
    C(0x60, 0xBFFF0000)
rows += [('dir_ep', dir_ep)]
# the zero-dot rule (DISP_1DOT_DEPTH, POLYGON_ATTR bit 13 clear) and clipped strips (gpu3d_gxfu FBS) against melonDS: polygons
# of no size and of a dot or two, some vertices a dot off, W around the limit, separate and strips, the reused pair of a strip
# clipped by its next vertex, limits from 0 to past every W, viewports small and whole
def dir_zdot(C):
    import random
    rnd = random.Random(13)
    C(0x10, 0)
    for v in [0x1000, 0, 0, 0, 0, 0x1000, 0, 0, 0, 0, 0x800, 0x1000, 0, 0, 0, 0]: C(0x16, v)     # w = z
    C(0x10, 2); C(0x15)
    for p in range(N):
        if p % 16 == 0:
            C.W(0x04000610, rnd.choice((0, 0, 1, 2, 4, 8, 16, 32, 0x7FFF)))
            C(0x60, rnd.choice((0xBFFF0000, 0xBFFF0000, 0x9F7F2010, 0x04040000)))
        prim = rnd.choice((0, 1, 2, 2, 3, 3))
        C(0x29, 0x001F00C0 | (rnd.random() < 0.2) << 13 | (rnd.random() < 0.5) << 12)
        C(0x40, prim)
        nv = (3, 4, rnd.choice((3, 4, 5, 7)), rnd.choice((4, 6, 8)))[prim]
        x0 = rnd.uniform(-0.9, 0.9); y0 = rnd.uniform(-0.9, 0.9); z0 = rnd.choice((0.3, 0.9, 1.0, 1.0, 2.0, 3.9))
        size = rnd.choice((0, 0, 0, 0.001, 0.004, 0.02)); cut = rnd.random() < 0.3
        for k in range(nv):
            C(0x20, (p * 37 + k * 411) & 0x7FFF)
            z = z0 * (1.0 if rnd.random() < 0.6 else rnd.choice((0.5, 0.9, 1.1)))
            x = (x0 + size * (k // 2)) * z; y = (y0 + size * (k % 2)) * z
            if cut and k >= nv - 2: x = rnd.choice((-1.3, 1.2)) * z
            z = min(z, 7.9); x = max(-7.9, min(7.9, x)); y = max(-7.9, min(7.9, y))
            C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(z))
        if rnd.random() < 0.6: C(0x41)
    C(0x60, 0xBFFF0000); C.W(0x04000610, 0x7FFF)
    C(0x10, 0); C(0x15); C(0x10, 2)
rows += [('dir_zdot', dir_zdot)]
# the lighting unit with NORMALs overlapped (gpu3d_gxlight3) against melonDS: 0-4 lights, NORMALs before every vertex, some or none, in
# bursts without a vertex, directly before a COLOR, a TEXCOORD, a BEGIN with another light mask, a state command it must wait for
# (materials, a light, the shininess table, the vector matrix); colours that clamp, lights behind the surface, SpecRecip at 0 and 2^18
def dir_lit(C):
    import random
    rnd = random.Random(17)
    def light(l):
        z = rnd.choice((0x200, 0x201, 0x1FF, 0x1FE, 0x300, 0x380, rnd.randrange(1024)))
        xy = (0, 0) if z in (0x200, 0x201, 0x1FF, 0x1FE) else (rnd.randrange(1024), rnd.randrange(1024))
        C(0x32, xy[0] | (xy[1] << 10) | (z << 20) | (l << 30)); C(0x33, rnd.randrange(0x8000) | (l << 30))
    def mat():
        a = rnd.choice((0x7FFF, 0x2108, rnd.randrange(0x8000)))
        C(0x30, a | (rnd.randrange(0x8000) << 16)); C(0x31, rnd.randrange(0x8000) | (rnd.randrange(0x8000) << 16) | (rnd.random() < 0.4) << 15)
    def shin():
        for i in range(32): C(0x34, rnd.randrange(1 << 32))
    for l in range(4): light(l)
    mat(); shin()
    nrm = lambda: rnd.choice((0x1FF << 20, 0x200 << 20, 0x201 << 20, rnd.randrange(1 << 30), rnd.randrange(1 << 30)))
    for p in range(N):
        r = rnd.random()
        if r < 0.10: mat()
        elif r < 0.18: light(rnd.randrange(4))
        elif r < 0.20: shin()
        elif r < 0.26:
            C(0x1A, 0x0F00); [C(0x1A, v) for v in (0x200, 0, -0x200, 0x0F00, 0, 0, 0, 0x1000)]
        elif r < 0.30: C(0x15)
        prim = rnd.choice((0, 0, 1, 2, 3))
        mask = rnd.choice((0, 1, 3, 5, 8, 7, 15, 15, rnd.randrange(16)))
        C(0x29, 0x001F00C0 | mask); C(0x40, prim)
        if rnd.random() < 0.3: C(0x29, 0x001F00C0 | rnd.randrange(16))       # (not taken until the next BEGIN)
        nv = (3 * rnd.choice((1, 2, 4)), 4 * rnd.choice((1, 2)), rnd.choice((3, 5, 9)), rnd.choice((4, 6, 10)))[prim]
        x0 = -0.95 + (p % 24) * 0.075; y0 = -0.95 + ((p // 24) % 24) * 0.075; mode = rnd.choice((1.0, 1.0, 0.34, 0.6)); t = rnd.random() < 0.3
        for k in range(nv):
            if rnd.random() < mode:
                for j in range(1 if rnd.random() < 0.92 else rnd.randrange(2, 6)): C(0x21, nrm())
            if t and rnd.random() < 0.8: C(0x22, rnd.randrange(1 << 32))
            if rnd.random() < 0.05: C(0x20, rnd.randrange(0x8000))
            x = x0 + 0.02 * (k // 2) + 0.005 * (k % 3); y = y0 + 0.04 * (k % 2)
            if rnd.random() < 0.5 or k == 0: C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(-0.5))
            else: C(0x25, f16(x) | (f16(y) << 16))
        if rnd.random() < 0.6: C(0x41)
        if rnd.random() < 0.05: C(0x21, nrm()); C(0x40, 0)
    C(0x15)
rows += [('dir_lit', dir_lit)]
# texture coordinates from the normal (mode 2: the front's sequence, gpu3d_gxeng TGN) against melonDS: a texture matrix that takes all three
# of the normal's components, and right behind each NORMAL a COLOR, a TEXCOORD, a vertex, another NORMAL or a POLYGON_ATTR
def dir_tgn(C):
    import random
    rnd = random.Random(23)
    C(0x10, 3); C(0x16, 0x1400)
    for v in (0x300, 0x80, 0, -0x500, 0x1200, 0x40, 0, 0x1B00, -0x1700, 0x1000, 0, 0x100, 0x80, 0, 0x1000): C(0x16, v & 0xFFFFFFFF)
    C(0x10, 2)
    C(0x32, 0x200 << 20); C(0x33, 0x7FFF); C(0x30, 0x2108 | (0x1084 << 16)); C(0x31, 0x1084)
    nrm = lambda: rnd.randrange(1 << 30)
    for p in range(N):
        prim = rnd.choice((0, 0, 1, 2, 3)); C(0x29, 0x001F00C0 | rnd.choice((0, 1))); C(0x2A, (2 << 30) | (3 << 20) | (3 << 23) | (7 << 26)); C(0x40, prim)
        nv = (3, 4, rnd.choice((3, 5)), rnd.choice((4, 6)))[prim]
        x0 = -0.95 + (p % 24) * 0.075; y0 = -0.95 + ((p // 24) % 24) * 0.075
        for k in range(nv):
            C(0x21, nrm()); r = rnd.random()
            if r < 0.3: C(0x20, rnd.randrange(0x8000))
            elif r < 0.5: C(0x22, rnd.randrange(1 << 32))
            elif r < 0.6: C(0x21, nrm())
            elif r < 0.7: C(0x29, 0x001F00C0 | rnd.choice((0, 1)))
            x = x0 + 0.02 * (k // 2) + 0.01 * (k % 3); y = y0 + 0.05 * (k % 2)
            if rnd.random() < 0.5: C(0x25, f16(x) | (f16(y) << 16))
            else: C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(-0.4))
rows += [('dir_tgn', dir_tgn)]
# texture coordinates from the vertex (mode 3: the front's sequence before the vertex's own transform, gpu3d_gxeng TG3) against melonDS: every
# vertex command and primitive, texture matrices whose products reach the result's 16 bits (Raw + ((V . T) >> 24)), vertices over CurVertex's
# whole range (position matrices that scale them back into view), and right behind a vertex what must not meet its sequence: a TEXCOORD, a COLOR,
# a NORMAL, another mode (a vertex in mode 0 to 2 without a TEXCOORD keeps the coordinates computed), a texture matrix, a position or projection
# matrix (the next vertex waits for the clip matrix), push and pop; right before one a TEXCOORD in mode 1 or a NORMAL in mode 2
def dir_tg3(C):
    import random
    rnd = random.Random(41)
    def words(cmd, vals):
        for v in vals: C(cmd, v & 0xFFFFFFFF)
    def tex():
        r = rnd.randrange(5); big = rnd.choice((0x1800, 0x40000, 0x4000000, 0x7FFFFFFF))
        C(0x10, 3)
        if r == 0: words(0x16, [rnd.randrange(-big, big) for _ in range(16)])
        elif r == 1: words(0x17, [rnd.randrange(-big, big) for _ in range(12)])
        elif r == 2: words(0x1B, [rnd.randrange(-0x3000, 0x3000) for _ in range(3)])
        elif r == 3: words(0x1C, [rnd.randrange(-0x3000, 0x3000) for _ in range(3)])
        else: words(0x1A, [rnd.randrange(-0x1800, 0x1800) for _ in range(9)])
        C(0x10, 2)
    def attr(mode): C(0x2A, (mode << 30) | (3 << 20) | (3 << 23) | (7 << 26) | rnd.randrange(8))
    scale = [1]
    def pos(s):                                  # vertices 1 to 8 times as large, back into view
        scale[0] = s; C(0x15); words(0x1B, [0x1000 // s] * 3)
    def vtx(x, y, first):
        k = rnd.randrange(6) if not first else 0; s = scale[0]; X, Y, Z = f16(x * s), f16(y * s), f16(-0.4 * s)
        if k <= 1: C(0x23, X | (Y << 16)); C(0x23, Z)
        elif k == 2: C(0x24, ((X >> 6) & 0x3FF) | (((Y >> 6) & 0x3FF) << 10) | (((Z >> 6) & 0x3FF) << 20))
        elif k == 3: C(0x25, X | (Y << 16))
        elif k == 4: C(0x26, X | (Z << 16)); C(0x27, Y | (Z << 16)) if rnd.random() < 0.3 else None
        else: C(0x28, rnd.randrange(-40, 41) & 0x3FF | (rnd.randrange(-40, 41) & 0x3FF) << 10 | (rnd.randrange(-8, 9) & 0x3FF) << 20)
    C(0x32, 0x200 << 20); C(0x33, 0x7FFF); C(0x30, 0x2108 | (0x1084 << 16)); C(0x31, 0x1084)
    tex(); attr(3)
    for p in range(N):
        prim = rnd.choice((0, 0, 1, 2, 3)); C(0x29, 0x001F00C0 | rnd.choice((0, 0, 1)))
        if rnd.random() < 0.15: pos(rnd.choice((1, 2, 4, 7)))
        if rnd.random() < 0.2: tex()
        attr(3); C(0x40, prim)
        nv = (3 * rnd.choice((1, 1, 2)), 4, rnd.choice((3, 5, 8)), rnd.choice((4, 6, 8)))[prim]
        x0 = -0.95 + (p % 24) * 0.075; y0 = -0.95 + ((p // 24) % 24) * 0.075; quiet = rnd.random() < 0.3
        for k in range(nv):
            if rnd.random() < 0.6: C(0x22, rnd.randrange(1 << 32))
            r = rnd.random()
            if r < 0.08: attr(1); C(0x22, rnd.randrange(1 << 32)); attr(3)
            elif r < 0.16: attr(2); C(0x21, rnd.randrange(1 << 30)); attr(3)
            vtx(x0 + 0.02 * (k // 2) + 0.01 * (k % 3), y0 + 0.05 * (k % 2), k == 0)
            if quiet: continue
            r = rnd.random()                     # right behind the vertex
            if r < 0.10: C(0x22, rnd.randrange(1 << 32))
            elif r < 0.18: C(0x20, rnd.randrange(0x8000))
            elif r < 0.26: C(0x21, rnd.randrange(1 << 30))
            elif r < 0.44: attr(rnd.choice((0, 0, 1, 2, 3)))
            elif r < 0.56: tex()
            elif r < 0.62: words(0x1C, (0, 0, rnd.randrange(-0x10, 0x10)))
            elif r < 0.66: C(0x10, 0); C(0x15); C(0x10, 2)
            elif r < 0.70: C(0x11); C(0x12, 1)
            elif r < 0.74: C(0x29, 0x001F00C0 | rnd.randrange(2))
            elif r < 0.77: C(0x2B, rnd.randrange(1 << 13))
            elif r < 0.80: C(0x72, rnd.randrange(1 << 30))
        if rnd.random() < 0.5: C(0x41)
    C(0x10, 3); C(0x15); C(0x10, 2); C(0x15)
rows += [('dir_tg3', dir_tg3)]
# VIEWPORT's words as a save state takes them (tb_geom --swords, behind each one; sw/savestate/gxwords.h): the full screen, windows, 256 lines
# (its height word is 0), one line, one dot, upside down, any; now and then a triangle
def dir_vpw(C):
    import random
    rnd = random.Random(43)
    C(0x29, 0x001F00C0)
    for p in range(N // 4):
        C(0x60, rnd.choice((0xBFFF0000, 0x9F7F2010, 0xB7F70808, 0xFFFF0000, 0x4FFF5000, 0x10FF1000, 0x20101010, 0x00FFBF00, rnd.randrange(1 << 32), rnd.randrange(1 << 32))))
        if rnd.random() < 0.3:
            C(0x40, 0)
            for x, y in ((-0.5, -0.5), (0.5, -0.4), (0.1, 0.6)): C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(-0.4))
            C(0x41)
rows += [('dir_vpw', dir_vpw)]


def dir_vpt(C):
    """a VIEWPORT between the vertices of one polygon, first in its list or after others (gpu3d_gxfin BGF: a BEGIN ends the making
    anew, so a vertex older than the write has to be made again in every other case)"""
    import random
    rnd = random.Random(29)
    C(0x10, 0); C(0x15); C(0x10, 2); C(0x15)
    C(0x29, 0x001F00C0)
    def vp(): x, y = rnd.randrange(0, 100), rnd.randrange(0, 60); C(0x60, x | y << 8 | (x + rnd.randrange(80, 155)) << 16 | (y + rnd.randrange(60, 130)) << 24)
    def v(x, y): C(0x20, rnd.randrange(0x8000)); C(0x24, (x & 0x3FF) | (y & 0x3FF) << 10 | (rnd.randrange(-20, 20) & 0x3FF) << 20)
    for n in range(260):
        prim = rnd.randrange(4); nv = (3, 4, 2, 2)[prim]
        if rnd.random() < 0.5: vp()
        C(0x40, prim)
        polys, at = rnd.randrange(1, 5), rnd.randrange(0, 4)
        x, y = rnd.randrange(-50, 30), rnd.randrange(-50, 30)
        tot = polys * nv + (0 if prim < 2 else 2 if prim == 3 else 1)
        cut = {rnd.randrange(0, tot)} | ({rnd.randrange(0, tot)} if rnd.random() < 0.3 else set())
        for k in range(tot):
            if k in cut: vp()
            q = k % nv
            if prim == 0: v(x + (0, 14, 3)[q] + 9 * (k // 3), y + (0, 2, 15)[q])
            elif prim == 1: v(x + (0, 12, 13, 1)[q] + 9 * (k // 4), y + (0, 1, 14, 13)[q])
            else: v(x + 7 * (k // 2) + (k & 1), y + 14 * (k & 1))
        C(0x41)


rows += [('dir_vpt', dir_vpt)]
# POS_TEST's and VEC_TEST's results stay until the next test (gpu3d_gxeng g_tres): each kind once in a frame, then polygons of every kind, whose
# vertices use the slot group the results are written in; tb_geom reads them again at the frame's end
def dir_tst(C):
    import random
    rnd = random.Random(29)
    C(0x72, 0x12345678 & 0x3FFFFFFF); C(0x71, f16(0.3) | (f16(-0.2) << 16)); C(0x71, f16(-0.4))
    for p in range(N):
        prim = rnd.choice((0, 1, 2, 3)); C(0x29, 0x001F00C0); C(0x40, prim)
        nv = (3 * rnd.choice((1, 2, 3)), 4 * rnd.choice((1, 2)), rnd.choice((3, 5, 9)), rnd.choice((4, 6, 10)))[prim]
        x0 = -0.95 + (p % 24) * 0.075; y0 = -0.95 + ((p // 24) % 24) * 0.075
        for k in range(nv):
            C(0x20, rnd.randrange(0x8000)); C(0x22, rnd.randrange(1 << 32))
            x = x0 + 0.02 * (k // 2) + 0.01 * (k % 3); y = y0 + 0.05 * (k % 2)
            C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(-0.4))
rows += [('dir_tst', dir_tst)]
# the vector and position matrices with elements past 16 bits (8.0 up), stored, restored and loaded over small ones and the other way round, then
# multiplied: gpu3d_gxeng's fit flags (mpfit, mvfit) must follow every way a matrix is written. VEC_TEST and POS_TEST read the products
def dir_vfit(C):
    import random
    rnd = random.Random(31)
    def el(big): return (rnd.randrange(-0x40000, 0x40000) if big and rnd.random() < 0.6 else rnd.randrange(-0x1800, 0x1800)) & 0xFFFFFFFF
    def m43(cmd, big):
        for k in range(12): C(cmd, el(big and k < 9) if k < 9 else rnd.randrange(-0x800, 0x800) & 0xFFFFFFFF)
    def m33(cmd, big):
        for k in range(9): C(cmd, el(big))
    C(0x10, 2)
    for s in range(6): m43(0x17, s & 1); C(0x13, s)
    for p in range(120):
        k = rnd.randrange(5)
        if k < 3: C(0x14, rnd.randrange(6))
        elif k == 3: m43(0x17, rnd.random() < 0.5)
        else: C(0x11); C(0x14, rnd.randrange(6)); C(0x12, 1)
        if rnd.random() < 0.5: C(0x10, 1); m43(0x17, False); C(0x10, 2)      # the position matrix alone small again: only the vector matrix's flag tells
        m = rnd.randrange(3)
        if m == 0: m33(0x1A, False)
        elif m == 1: m43(0x19, False)
        else: m33(0x1A, True)
        C(0x72, rnd.randrange(1 << 30)); C(0x71, f16(0.3) | (f16(-0.2) << 16)); C(0x71, f16(-0.4))
    C(0x15); C(0x40, 0)
    for k in range(3): C(0x24, (0, 0x08, 0x08 << 10)[k])
rows += [('dir_vfit', dir_vfit)]
# every matrix command with parameters and matrices over the whole 32 bits, in the four matrix modes (gpu3d_gxeng M32: the lanes' 27-bit and 5-bit
# parts). tb_geom --mread 1 reads the clip and the vector matrix after every command; the texture matrix shows in the vertices' coordinates
# (TEXIMAGE_PARAM's mode 1) under small position and projection matrices
def m32_word(rnd):
    r = rnd.random()
    if r < 0.15:
        return rnd.choice((0, 1, 0xFFFFFFFF, 0x7FFFFFFF, 0x80000000, 0x80000001, 0x07FFFFFF, 0x08000000, 0xF8000000, 0xF7FFFFFF, 0x04000000, 0x03FFFFFF,
                           0xFBFFFFFF, 0xFC000000, 0x1000, 0xFFFFF000, 0x1FFFF, 0x20000, 0xFFFE0000, 0xFFFDFFFF))
    b = rnd.choice((13, 18, 24, 27, 28, 31, 32, 32, 32))
    return rnd.randrange(-(1 << (b - 1)), 1 << (b - 1)) & 0xFFFFFFFF
M32_N = {0x16: 16, 0x17: 12, 0x18: 16, 0x19: 12, 0x1A: 9, 0x1B: 3, 0x1C: 3}
def dir_m32(C):
    import random
    rnd = random.Random(53)
    C(0x2A, (1 << 30) | (3 << 20) | (3 << 23) | (7 << 26))
    for p in range(260):
        mode = rnd.randrange(4)
        C(0x10, mode)
        for _ in range(rnd.choice((1, 1, 2, 3))):
            cmd = rnd.choice((0x16, 0x17, 0x18, 0x18, 0x18, 0x19, 0x19, 0x19, 0x1A, 0x1A, 0x1A, 0x1B, 0x1B, 0x1C, 0x1C))
            for k in range(M32_N[cmd]): C(cmd, m32_word(rnd))
        if rnd.random() < 0.3: C(0x72, rnd.randrange(1 << 30))
        if rnd.random() < 0.3: C(0x71, rnd.randrange(1 << 32)); C(0x71, rnd.randrange(1 << 16))
        if mode == 3 or rnd.random() < 0.2:                      # a triangle under the texture matrix as it is
            C(0x10, 0); C(0x15); C(0x10, 1); C(0x15)
            C(0x29, 0x001F00C0); C(0x40, 0)
            x0 = -0.95 + (p % 24) * 0.075; y0 = -0.95 + (p // 24) * 0.15
            for x, y in ((0, 0), (0, 0.05), (0.05, 0.05)):
                C(0x22, rnd.randrange(1 << 32)); C(0x23, f16(x0 + x) | (f16(y0 + y) << 16)); C(0x23, f16(-0.4))
            C(0x41)
rows += [('dir_m32', dir_m32)]
# matrix commands cut short: k parameters of one, then another command of one parameter (or none), and another matrix command, whose parameters go on
# from the k (melonDS's ExecParamCount): the 4x4's and the 4x3's stand at other places in the lanes (gpu3d_gxeng s_seq, GXENG_M32_SEQ_MUT)
def dir_cut(C):
    import random
    rnd = random.Random(59)
    S = lambda v: v & 0xFFFFFFFF
    el = lambda: S(rnd.randrange(-0x1800, 0x1800)) if rnd.random() < 0.7 else m32_word(rnd)
    n = 0                                                        # parameters waiting
    for p in range(700):
        if rnd.random() < 0.3: C(0x10, rnd.choice((0, 1, 2, 2, 3)))
        elif rnd.random() < 0.1: C(0x15)
        elif rnd.random() < 0.1: C(0x20, rnd.randrange(0x8000))
        if n == 0 and rnd.random() < 0.06: C(0x23, rnd.randrange(1 << 32)); n = 1      # a VTX_16's first word alone
        cmd = rnd.choice((0x16, 0x17, 0x18, 0x18, 0x19, 0x19, 0x1A, 0x1A, 0x1B, 0x1C))
        need = max(1, M32_N[cmd] - n)
        k = need if rnd.random() < 0.6 or need == 1 else rnd.randrange(1, need)
        for _ in range(k): C(cmd, el())
        n = 0 if k == need else n + k
    while n:                                                     # (none left waiting: the next frame starts whole)
        C(0x18, el()); n = (n + 1) % 16
    C(0x10, 2); C(0x15)
rows += [('dir_cut', dir_cut)]
# lights: LIGHT_VECTORs in every direction, the axes' ends and (0, 0, -1) among them (SpecRecip's divisor 0 or negative), under vector matrices that
# scale, each with a NORMAL and its vertex right behind, 1 to 4 lights, the shininess table on and off
def dir_lv(C):
    import random
    rnd = random.Random(37)
    v10 = lambda x, y, z: (x & 0x3FF) | ((y & 0x3FF) << 10) | ((z & 0x3FF) << 20)
    ends = [(0, 0, -512), (0, 0, 511), (0, 0, -511), (-512, -512, -512), (511, 511, 511), (0, 0, 0), (511, 0, 0), (0, -512, 0), (3, -2, -510), (300, 0, -415), (0, 0, 256), (40, -30, 256), (0, 0, -256), (-60, 25, -256)]   # (z 256 under a scale of 2: divisor 0)
    vec = lambda: v10(*(rnd.choice(ends) if rnd.random() < 0.4 else [rnd.randrange(-512, 512) for _ in range(3)]))
    for k in range(32): C(0x34, rnd.randrange(1 << 32))
    for i in range(4): C(0x32, vec() | (i << 30)); C(0x33, rnd.randrange(0x8000) | (i << 30))
    for p in range(1200):
        if p % 16 == 0:
            C(0x10, 1); C(0x15); C(0x10, 2); s = rnd.choice((0x1000, 0x1000, 0x2000, 0x3800, 0x0800)); m = rnd.randrange(4)
            r = ((s, 0, 0, 0, s, 0, 0, 0, s), (0, s, 0, 0, 0, s, s, 0, 0), (-s, 0, 0, 0, s, 0, 0, 0, -s), (0xB50, 0xB50, 0, -0xB50, 0xB50, 0, 0, 0, s))[m]
            for w in r: C(0x1A, w & 0xFFFFFFFF)
            C(0x10, 1); C(0x15); C(0x10, 2)                             # (the position matrix back to identity, the vector matrix kept)
        C(0x29, 0x001F00C0 | rnd.randrange(1, 16)); C(0x40, 0)
        if rnd.random() < 0.5: C(0x30, rnd.randrange(1 << 32)); C(0x31, rnd.randrange(1 << 32))
        x0 = -0.95 + (p % 24) * 0.075; y0 = -0.95 + (p // 24 % 15) * 0.12
        for k in range(3):
            for i in rnd.sample(range(4), rnd.choice((0, 1, 1, 2, 4))): C(0x32, vec() | (i << 30))
            for _ in range(rnd.choice((1, 1, 2))): C(0x21, vec())
            if rnd.random() < 0.3: C(0x33, rnd.randrange(0x8000) | (rnd.randrange(4) << 30))
            x = x0 + (0, 0, 0.05)[k]; y = y0 + (0, 0.08, 0.08)[k]
            C(0x25, f16(x) | (f16(y) << 16)) if rnd.random() < 0.5 else (C(0x23, f16(x) | (f16(y) << 16)), C(0x23, f16(-0.4)))
rows += [('dir_lv', dir_lv)]
# matrix commands right behind each other while the engine is behind (separate quads clipped at a corner, then loads and products
# of different values): the parameters of the second come while the first still runs (GX_MPC, GXENG_MPC_MUT)
def dir_mpc(C):
    import random
    rnd = random.Random(41)
    S = lambda v: v & 0xFFFFFFFF
    def mtx43():
        a, b = rnd.randrange(-600, 600), rnd.randrange(-600, 600)
        return [S(x) for x in (0x1000 + a, b, 0, -b, 0x1000 + a, 0, 0, 0, 0x1000, rnd.randrange(-900, 900), rnd.randrange(-900, 900), rnd.randrange(-300, 300))]
    def cmd(k):
        m = mtx43()
        if k == 0: [C(0x17, x) for x in m]
        elif k == 1: [C(0x16, x) for x in m[0:3] + [0] + m[3:6] + [0] + m[6:9] + [0] + m[9:12] + [0x1000]]
        elif k == 2: [C(0x19, x) for x in m]
        elif k == 3: [C(0x18, x) for x in m[0:3] + [0] + m[3:6] + [0] + m[6:9] + [0] + m[9:12] + [0x1000]]
        elif k == 4: [C(0x1A, x) for x in m[:9]]
        elif k == 5: [C(0x1C, x) for x in m[9:12]]
        else: [C(0x1B, S(0x1000 + rnd.randrange(-300, 300))) for _ in range(3)]
    for p in range(260):
        C(0x10, 2); C(0x15); C(0x29, 0x001F00C0); C(0x40, 1)
        for q in range(rnd.choice((1, 2, 4))):
            x = rnd.choice((0.8, -1.2, 0.1)); y = rnd.choice((0.8, -1.2, 0.1))
            for dx, dy in ((0, 0), (0, 0.4), (0.4, 0.4), (0.4, 0)): C(0x23, f16(x + dx) | (f16(y + dy) << 16)); C(0x23, f16(-0.4))
        C(0x10, rnd.choice((1, 2, 2, 2)))
        for _ in range(rnd.choice((2, 2, 3))): cmd(rnd.randrange(7))
        C(0x10, 2)
        for dx, dy in ((0, 0), (0, 0.05), (0.05, 0.05), (0.05, 0)):
            C(0x21, 0x1FF << 20); C(0x23, f16(-0.5 + p % 20 * 0.05 + dx) | (f16(-0.5 + p // 20 * 0.06 + dy) << 16)); C(0x23, f16(-0.4))
rows += [('dir_mpc', dir_mpc)]
# the state commands' own cost, and in a triangle list (the drain of the vertex front included)
SHIN = lambda i, k: 0x01010101 * (k * 7 & 0xFF)
rows += [('cmd_speemi', simple(0x31, 1, lambda i, k: (i * 37) & 0x7FFF)),
         ('cmd_lightvec', simple(0x32, 1, lambda i, k: (i * 3 & 0x1FF) | (0x200 << 20) | ((i & 3) << 30))),
         ('cmd_lightcol', simple(0x33, 1, lambda i, k: (i * 37) & 0x7FFF | ((i & 3) << 30))),
         ('cmd_shininess', simple(0x34, 32, SHIN)), ('cmd_texpal', simple(0x2B, 1, lambda i, k: i & 0xFFF)),
         ('seq_tri_lightvec', tri_state(lambda p: [(0x32, (p * 3 & 0x1FF) | (0x200 << 20))])),
         ('seq_tri_lightcol', tri_state(lambda p: [(0x33, (p * 37) & 0x7FFF)])),
         ('seq_tri_teximage', tri_state(lambda p: [(0x2A, (3 << 20) | (3 << 23) | (7 << 26) | (p & 1))])),
         ('seq_tri_texpal', tri_state(lambda p: [(0x2B, p & 0xFFF)])),
         ('seq_tri_pushpop', tri_state(lambda p: [(0x11, 0), (0x12, 1)])),
         ('seq_tri_mode', tri_state(lambda p: [(0x10, 0), (0x10, 2)])),
         ('seq_tri_store', tri_state(lambda p: [(0x13, 1)])),
         ('seq_tri_scale', tri_state(lambda p: [(0x1B, 0x1000)] * 3)),
         ('seq_tri_mult33', tri_state(lambda p: [(0x1A, v) for v in (0x1000, 0, 0, 0, 0x1000, 0, 0, 0, 0x1000)])),
         ('seq_tri_mult43', tri_state(lambda p: [(0x19, v) for v in (0x1000, 0, 0, 0, 0x1000, 0, 0, 0, 0x1000, 0, 0, 0)])),
         ('seq_tri_load43', tri_state(lambda p: [(0x17, v) for v in (0x1000, 0, 0, 0, 0x1000, 0, 0, 0, 0x1000, 0, 0, 0)]))]
# each matrix command in every matrix mode (the DS's cost depends on it: gpu3d_gxfront DSCOST), and the tests
I43 = (0x1000, 0, 0, 0, 0x1000, 0, 0, 0, 0x1000, 0, 0, 0)
I44 = (0x1000, 0, 0, 0, 0, 0x1000, 0, 0, 0, 0, 0x1000, 0, 0, 0, 0, 0x1000)
def in_mode(m, cmd, words):
    def body(C):
        C(0x10, m)
        if cmd == 0x14: C(0x13, 0)
        for i in range(N):
            if cmd == 0x12: C(0x11, 0); C(0x12, 1)
            elif not words: C(cmd)
            for v in words if cmd != 0x12 else (): C(cmd, v)
    return body
for m in range(4):
    rows += [(f'mode{m}_{n}', in_mode(m, c, w)) for n, c, w in (
        ('ident', 0x15, ()), ('pushpop', 0x12, ()), ('restore', 0x14, (0,)), ('load44', 0x16, I44), ('load43', 0x17, I43), ('mult44', 0x18, I44),
        ('mult43', 0x19, I43), ('mult33', 0x1A, (0x1000, 0, 0, 0, 0x1000, 0, 0, 0, 0x1000)), ('scale', 0x1B, (0x1000,) * 3), ('trans', 0x1C, (0, 0, 0)))]
rows += [('mode2_empty', lambda C: C(0x10, 2))]
# CM2: VIEWPORT alone; BOX_TEST by its outcome (the DS: 257 cycles inside, 103 outside one plane, 126 to 651 across one); then boxes of every
# kind under every kind of matrix, with polygons and state commands behind them, and SHININESS tables with a lit vertex right before and behind
rows += [('cmd_viewport', simple(0x60, 1, lambda i, k: 0xBFFF0000 | (i & 7)))]
def box(C, x, y, z, w, h, d): C(0x70, f16(x) | (f16(y) << 16)); C(0x70, f16(z) | (f16(w) << 16)); C(0x70, f16(h) | (f16(d) << 16))
def boxes(*b):
    def body(C):
        for i in range(N): box(C, *b[i % len(b)])
    return body
OUTB = [(1.1, 0, 0, .2, .2, .2), (-1.3, 0, 0, .2, .2, .2), (0, 1.1, 0, .2, .2, .2), (0, -1.3, 0, .2, .2, .2), (0, 0, 1.1, .2, .2, .2), (0, 0, -1.3, .2, .2, .2)]
rows += [('cmd_box_out', boxes(*OUTB))] + [(f'cmd_box_out{k}', boxes(b)) for k, b in enumerate(OUTB)]
rows += [('cmd_box_inside', boxes((-.1, -.1, -.1, .2, .2, .2))), ('cmd_box_across', boxes((.9, -.1, -.1, .2, .2, .2))), ('cmd_box_corner', boxes((.9, .9, .9, .2, .2, .2))),
         ('cmd_box_around', boxes((-1.5, -1.5, -1.5, 3, 3, 3)))]
def dir_box(C):
    import random
    rnd = random.Random(61)
    v = lambda: rnd.choice((-1.0, 1.0, -1.0 - 1 / 4096, 1.0 + 1 / 4096, 1.0 - 1 / 4096, 0, -1.2, 1.2, rnd.uniform(-2, 2), rnd.uniform(-2, 2), rnd.uniform(-7.9, 7.9)))
    e = lambda: rnd.choice((0, 1 / 4096, 0.1, 0.2, rnd.uniform(0, 2), rnd.uniform(-1, 1), rnd.uniform(-7.9, 7.9)))
    for p in range(N // 2):
        r = rnd.random()
        if r < .15: C(0x15)
        elif r < .30: [C(0x1B, int(4096 * rnd.choice((.5, .9, 1, 1.5, -1)))) for _ in range(3)]
        elif r < .45: [C(0x1C, int(4096 * rnd.uniform(-.5, .5)) & 0xFFFFFFFF) for _ in range(3)]
        elif r < .50:
            C(0x10, 0); [C(0x16, x & 0xFFFFFFFF) for x in (4096, 0, 0, 0, 0, 5461, 0, 0, 0, 0, -4227, -4096, 0, 0, -540, rnd.choice((0, 4096)))]; C(0x10, 2)
        elif r < .53: C(0x10, 0); C(0x15); C(0x10, 2); C(0x15)
        for _ in range(rnd.choice((1, 1, 2, 4))): box(C, v(), v(), v(), e(), e(), e())
        r = rnd.random()
        if r < .25: C(0x71, rnd.randrange(1 << 32)); C(0x71, rnd.randrange(1 << 16))
        elif r < .5: C(0x72, rnd.randrange(1 << 30))
        elif r < .8:
            C(0x29, 0x001F00C0); C(0x40, rnd.randrange(4))
            for k in range(rnd.choice((3, 4, 8))):
                C(0x20, rnd.randrange(1 << 15)); C(0x23, f16(-.5 + .1 * (k // 2) + .02 * (k % 3)) | (f16(-.4 + .2 * (k % 2)) << 16)); C(0x23, f16(-.3))
        elif r < .9: C(0x60, 0xBFFF0000 | rnd.randrange(64))
    C(0x10, 0); C(0x15); C(0x10, 2); C(0x15)
def dir_shin(C):
    import random
    rnd = random.Random(67)
    for l in range(4): C(0x32, rnd.randrange(1 << 30) | l << 30); C(0x33, 0x7FFF | l << 30)
    C(0x30, 0x7FFF | 0x2108 << 16)
    for p in range(N // 8):
        C(0x31, rnd.randrange(1 << 15) | (p % 5 != 0) << 15 | rnd.randrange(1 << 15) << 16)
        C(0x29, 0x001F00C0 | rnd.randrange(16)); C(0x40, 0)
        x0 = -.95 + p % 24 * .075; y0 = -.95 + p // 24 % 24 * .075
        for k in range(6):
            for _ in range(rnd.choice((1, 1, 3))): C(0x21, rnd.choice((rnd.randrange(1 << 30), 0x200 << 20, 0x1FF << 20)))
            if rnd.random() < .5: [C(0x34, rnd.randrange(1 << 32)) for _ in range(32)]
            C(0x23, f16(x0 + .02 * (k // 2)) | (f16(y0 + .04 * (k % 2)) << 16)); C(0x23, f16(-.5))
# (one corner alone on the near side of a plane, which takes a sheared matrix: each corner's own outcode counts)
def dir_boxc(C):
    import random
    rnd = random.Random(71)
    for p in range(N // 2):
        a = rnd.randrange(3); sg = rnd.choice((-1, 1)); sh = [rnd.choice((-1, 1)) * rnd.uniform(.5, .95) for _ in range(3)]; sh[a] = 1
        m = [[4096 * (i == j) for j in range(3)] for i in range(3)]
        for i in range(3): m[i][a] = int(4096 * sh[i])
        C(0x15); [C(0x1A, v & 0xFFFFFFFF) for w in m for v in w]
        e = [rnd.choice((-1, 1)) * rnd.uniform(.1, .5) for _ in range(3)]; q = [rnd.uniform(-.2, .2) for _ in range(3)]
        lo = sum(min(0, sg * sh[i] * e[i]) for i in range(3))
        q[a] = sg * (1 - lo - rnd.uniform(-.05, .1)) - sum(sh[i] * q[i] for i in range(3) if i != a)       # (the lowest corner around the plane)
        box(C, *q, *e)
    C(0x15)
rows += [('dir_box', dir_box), ('dir_boxc', dir_boxc), ('dir_shin', dir_shin)]
# Fill Screen with 230 real lines (gpu3d_gxeng F230, tb_geom --fill 1): the viewport goes between the whole height and a part of it, and the projection
# between a perspective and none, with no other matrix command, right behind the last vertex of a list; triangles over the top and bottom edges.
# dir_f230m: the viewport between the vertices of a list too
def dir_f230(C, mid=False):
    import random
    rnd = random.Random(230 + mid)
    def vp(whole): C(0x60, 0xBFFF0000 if whole else rnd.choice((0xBFFF0100, 0xBEFF0000, 0x9F7F2010, 0xB7F70808, 0x5FFF0000)))
    def proj(persp):
        C(0x10, 0); [C(0x16, v & 0xFFFFFFFF) for v in ((0x1000, 0, 0, 0, 0, 0x1555, 0, 0, 0, 0, -0x1100, -0x1000, 0, 0, -0x400, 0) if persp else (0x800, 0, 0, 0, 0, 0xAAA, 0, 0, 0, 0, -0x400, 0, 0, 0, 0, 0x1000))]; C(0x10, 2)
    proj(True); C(0x15); C(0x29, 0x001F00C0); vp(True)
    for n in range(420):
        r = rnd.random()
        if r < 0.45: vp(rnd.random() < 0.5)
        elif r < 0.6: proj(rnd.random() < 0.6)
        elif r < 0.7: proj(rnd.random() < 0.6); vp(rnd.random() < 0.5)
        C(0x40, 0); z = -rnd.uniform(1.2, 3); x, y = rnd.uniform(-1.2, 1) * -z, rnd.uniform(-1.1, 1.1) * -z * 0.75
        for k in range(3 * rnd.randrange(1, 3)):
            if mid and rnd.random() < 0.1: vp(rnd.random() < 0.5)
            C(0x20, rnd.randrange(0x8000)); C(0x23, f16(x + rnd.uniform(-.4, .4)) | f16(y + rnd.uniform(-.5, .5)) << 16); C(0x23, f16(z + rnd.uniform(-.2, .2)))
        if rnd.random() < 0.5: C(0x41)
    C(0x10, 0); C(0x15); C(0x10, 2); C(0x15); C(0x60, 0xBFFF0000)
rows += [('dir_f230', dir_f230), ('dir_f230m', lambda C: dir_f230(C, True))]
# dir_f230w: the clip matrix's y column up to its whole range (32 bits; times 192/230 beyond 2^29 too), under small coordinates that such a matrix
# still puts in the picture; a POS_TEST after every second list
def dir_f230w(C):
    import random
    rnd = random.Random(2302)
    C(0x60, 0xBFFF0000); C(0x29, 0x001F00C0)
    for n in range(200):
        yy = rnd.choice((-1, 1)) * rnd.randrange(100000, 524000) * 0x1000; zy = rnd.choice((-1, 0, 1)) * rnd.randrange(0, 200000) * 0x1000
        C(0x10, 0); [C(0x16, v & 0xFFFFFFFF) for v in (60 << 12, 0, 0, 0, 0, yy, 0, 0, 0, zy // 0x1000, -0x1100, -(60 << 12), 0, rnd.randrange(-20 << 12, 20 << 12), -0x400, 0)]
        C(0x10, 2); C(0x15); C(0x40, 0)
        for k in range(3): C(0x20, rnd.randrange(0x8000)); C(0x23, f16(rnd.uniform(-1, 1)) | (rnd.randrange(-3, 4) & 0xFFFF) << 16); C(0x23, f16(-rnd.uniform(.8, 1.3)))
        C(0x41)
        if n & 1: C(0x71, f16(rnd.uniform(-1, 1)) | (rnd.randrange(-3, 4) & 0xFFFF) << 16); C(0x71, f16(-1))
    C(0x10, 0); C(0x15); C(0x10, 2); C(0x15)
rows += [('dir_f230w', dir_f230w)]
def beginend(C):
    for i in range(N): C(0x40, 1); C(0x41)
rows = [(n, beginend if n == 'cmd_beginend' else b) for n, b in rows]
for name, body in rows: trace(name, body)
print(f'{len(rows)} traces, N {N}')
