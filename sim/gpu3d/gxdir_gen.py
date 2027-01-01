#!/usr/bin/env python3
"""Directed census GX traces (NDSGX001, gxmax_gen.py's format) for engine31 step 2's timing windows (the split, GX_SPLIT,
on the MS card line). Each sweeps its pattern over the spacings that decide whether the window is met, so one run of
tb_geom --trace meets it on the card's timing and its mutant changes the records (or trips a check):

  gxdir_dirtynow  a matrix command, then a vertex in texture mode 3 (a stop) at the FIFO head as DIRTYD (dirty(1)
                  with its DISP) dispatches: it must see dirty set and update the clip matrix (GXENG_DIRTYNOW_MUT)
  gxdir_mmio      a matrix command (dirty), TEXCOORDs (mode 1: TC1 on the lanes), then an at-once CLIPMTX_RESULT
                  read ('R' record): the read's CLIPUPD runs CLIPL on the lanes while entries the DS timing model
                  has not released yet wait; the front must stay held (GXENG_SP_MMIO_MUT)
  gxdir_texm      two TEXIMAGE_PARAMs of different texture-coordinate modes queued behind polygon tokens, then
                  TEXCOORDs and vertices: the front's mode is the later one's while the earlier one's words are
                  written (GXENG_SP_TEXM_MUT)
  gxdir_tw        TEXIMAGE_PARAM tokens right before polygon tokens, with the write slot busy (the lighting unit's
                  colour writes, the front's queued words): the polygon's job waits for the parameter's five words
                  (GXENG_SP_TW_MUT)
  gxdir_far       polygons wholly beyond, crossing and inside the far plane (GXENG_FARREJ_MUT)
  gxdir_testw     POS_TEST and VEC_TEST right after separate polygons: they wait for a background phase 1 whose list
                  may hold group 7, whose words 8-13 they write (GXENG_SP_TESTW_MUT; run with --poready, --pofin)

    sim/gpu3d/gxdir_gen.py OUTDIR
"""
import os, struct, sys

out = sys.argv[1]


def f16(x): return int(round(x * 4096)) & 0xFFFF
def fx(x): return int(round(x * 4096)) & 0xFFFFFFFF


class T:
    def __init__(self):
        self.b = bytearray(b'NDSGX001')
        self.b += b'V' + struct.pack('<I', 0) + bytes(9)
        for sz in (0x20000, 0x20000, 0x20000, 0x20000, 0x10000, 0x4000, 0x4000, 0x8000, 0x4000):
            self.b += bytes(sz)
        self.fr = 0

    def C(self, c, p=0): self.b.extend(b'C' + struct.pack('<BI', c, p & 0xFFFFFFFF))

    def R(self, addr): self.b.extend(b'R' + struct.pack('<I', addr))      # tb_geom: a register read, at once

    def F(self):
        self.C(0x50, 0)
        self.fr += 1
        self.b.extend(b'F' + struct.pack('<IIIII', 2 * self.fr - 1, 0, 0, 0, 0) + b'\0' + bytes(64 + 16)
                      + struct.pack('<II', 0, 0) + bytes(32) + struct.pack('<II', 0x3F000000 | (31 << 16), 0x7FFF))

    def save(self, name):
        open(os.path.join(out, name + '.gx.bin'), 'wb').write(self.b)

    # a perspective-like projection with a translation row beyond 16 bits (CLIPL's row 12 written first: PTF false)
    def setup(self, big_t=True):
        C = self.C
        C(0x10, 0)
        for v in [fx(1.0), 0, 0, 0, 0, fx(1.25), 0, 0, 0, 0, fx(-1.0), fx(-8.0),          # w = -8 z: the view holds the translation
                  fx(9.5 if big_t else 0.25), fx(-7.25 if big_t else 0.125), fx(-0.5), 0]:
            C(0x16, v)
        C(0x10, 3)                                                  # a texture matrix far from the identity
        for v in [fx(2.0), fx(0.5), 0, 0, fx(-0.25), fx(1.5), 0, 0, 0, 0, fx(1.0), 0, fx(3.0), fx(-2.0), 0, fx(1.0)]:
            C(0x16, v)
        C(0x10, 2); C(0x15)
        C(0x1C, fx(0.0)); C(0x1C, fx(0.0)); C(0x1C, fx(-2.0))
        C(0x60, 0xBFFF0000)

    def tri(self, i, k, tex=None, normal=False, first=None, big=False):
        """a triangle near the view's middle (the clip matrix's changes move it), i its index, k a variant; first: its
        first vertex as a one-word command ('10', 'xy', 'diff': the dispatcher takes it whole at one DISP; VTX_16's
        first word is a parameter collect)"""
        C = self.C
        x0 = -0.6 + (i % 13) * 0.09; y0 = -0.5 + ((i // 13) % 11) * 0.09; d = 0.07; z = 0.2 + (k % 5) * 0.1
        if big: x0, y0, d = -6.0 - 0.1 * (i % 5), -5.0, 12.0     # across the view's sides: the microcode clips it (a long job)
        q = lambda v: int(round(v * 64)) & 0x3FF
        for j, (x, y) in enumerate(((x0, y0), (x0, y0 + d), (x0 + d, y0 + d))):
            if normal: C(0x21, (0x1FF - 40 * j) | (0x100 << 10) | ((0x3FF - 64 * j) << 20))
            if tex is not None: C(0x22, ((tex + 16 * j) & 0xFFF) | (((tex * 3 + 32 * j) & 0xFFF) << 16))
            if j == 0 and first == '10': C(0x24, q(x) | (q(y) << 10) | (q(z) << 20))
            elif j == 0 and first == 'xy': C(0x25, f16(x) | (f16(y) << 16))
            elif j == 0 and first == 'diff': C(0x28, (8 & 0x3FF) | ((0x3F8 & 0x3FF) << 10) | (4 << 20))
            else: C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(z))


TEXP_MODE = lambda mode, fmt=7: (mode << 30) | (fmt << 26) | (3 << 20) | (3 << 23) | 0x100   # 64 x 64, format fmt
MATS = ['trans', 'ident', 'mul43', 'mul44', 'mul33', 'scale', 'load43', 'load44', 'pop', 'restore']


def mat(t, kind, j):
    C = t.C
    s = 0.05 * ((j % 7) - 3)
    if kind == 'trans': C(0x1C, fx(s)); C(0x1C, fx(-s)); C(0x1C, fx(0.1))
    elif kind == 'ident': C(0x15)
    elif kind == 'mul43':
        for v in [fx(1.0), 0, fx(s), 0, fx(1.0), 0, 0, 0, fx(1.0), fx(s), fx(0.05), 0]: C(0x19, v)
    elif kind == 'mul44':
        for v in [fx(1.0), 0, 0, 0, 0, fx(1.0), fx(s), 0, 0, 0, fx(1.0), 0, fx(-s), 0, fx(0.1), fx(1.0)]: C(0x18, v)
    elif kind == 'mul33':
        for v in [fx(1.0), fx(s), 0, 0, fx(1.0), 0, 0, 0, fx(1.0)]: C(0x1A, v)
    elif kind == 'scale': C(0x1B, fx(1.0 + s)); C(0x1B, fx(1.0 - s)); C(0x1B, fx(1.0))
    elif kind == 'load43':
        for v in [fx(1.0), 0, 0, 0, fx(1.0), 0, 0, 0, fx(1.0), fx(s), fx(s), fx(-2.0)]: C(0x17, v)
    elif kind == 'load44':
        for v in [fx(1.0), 0, 0, 0, 0, fx(1.0), 0, 0, 0, 0, fx(1.0), 0, fx(-s), fx(s), fx(-2.0), fx(1.0)]: C(0x16, v)
    elif kind == 'pop': C(0x11); C(0x1C, fx(s)); C(0x1C, 0); C(0x1C, 0); C(0x12, 1)
    elif kind == 'restore': C(0x13, 5); C(0x1C, 0); C(0x1C, fx(s)); C(0x1C, 0); C(0x14, 5)


# ---- gxdir_dirtynow: texture mode 3 (each vertex a stop), a matrix command between triangles
t = T()
for fr in range(4):
    t.setup()
    t.C(0x2A, TEXP_MODE(3)); t.C(0x29, 0x001F00C0); t.C(0x40, 0)
    i = 0
    for rep in range(4):
        for kind in MATS:
            for pad in range(3):                    # 0-2 COLORs before the command (the front's own)
                # its first vertex updates the clip matrix (dirty 0 after it); clipped, its job keeps the microcode behind
                # the DS timing model, which meanwhile releases the matrix command and the vertex after it
                t.tri(i, fr, tex=i * 5, big=True); i += 1
                for _ in range(pad): t.C(0x20, (i * 977) & 0x7FFF)
                mat(t, kind, i + fr)
                # the vertex right after the command (no TEXCOORD between: texture mode 3 takes the vertex's own)
                t.tri(i, fr + 1, first=('10', 'xy', 'diff')[(i // 2) % 3]); i += 1
    t.C(0x41); t.F()
t.save('gxdir_dirtynow')

# ---- gxdir_mmio: a matrix command, TEXCOORDs in mode 1, an at-once clip-matrix read, then triangles
t = T()
for fr in range(4):
    t.setup(big_t=fr % 2 == 0)
    t.C(0x2A, TEXP_MODE(1)); t.C(0x29, 0x001F00C0)
    i = 0
    for rep in range(3):
        for kind in MATS:
            for n in range(1, 6):                    # TEXCOORDs (and COLORs) after the command, before the read
                mat(t, kind, i + fr)
                for k in range(n):
                    t.C(0x22, ((i * 13 + k * 7) & 0xFFF) | ((i * 29 + k) & 0xFFF) << 16)
                    if k % 2: t.C(0x20, (i * 31 + k) & 0x7FFF)
                t.R(0x04000640 + 4 * ((i + n) % 16))
                t.C(0x40, 0); t.tri(i, fr, tex=i * 3); t.C(0x41); i += 1
    t.F()
t.save('gxdir_mmio')

# ---- gxdir_texm: polygons queue tokens; two TEXIMAGE_PARAMs of different modes; fillers; TEXCOORD + vertices
t = T()
for fr in range(4):
    t.setup()
    t.C(0x29, 0x001F00C0); t.C(0x40, 0)
    i = 0
    for k in range(0, 7):                            # polygons before (their tokens ahead in the queue)
        for j in range(0, 9):                        # filler tokens (PLTT_BASE, POLYGON_ATTR) after the two
            for (a, b) in ((1, 0), (0, 1)):
                for _ in range(k): t.tri(i, fr, tex=i * 11); i += 1
                t.C(0x2A, TEXP_MODE(a, 2 + (i % 5))); t.C(0x2A, TEXP_MODE(b, 3 + (i % 4)))
                for q in range(j): t.C(0x2B if q % 2 else 0x29, (i * 3 + q) & 0x1FFF if q % 2 else 0x001F00C0)
                t.tri(i, fr + 2, tex=i * 13); i += 1
    t.C(0x41); t.F()
t.save('gxdir_texm')

# ---- gxdir_tw: a clipped triangle (a long job); meanwhile the front queues a TEXIMAGE_PARAM and a triangle's polygon,
# then works through a train of NORMALs (two lights). When the clipped job ends, the microcode takes the parameter's
# token and the lighting unit's colour writes (lu_fin) take write slots from its five words; the next polygon's job
# writes its temporaries T, T + 1 (two of the five) from its fourth instruction on: it must wait for the words
t = T()
for fr in range(4):
    t.setup()
    C = t.C
    C(0x32, 0x1FF | (0x100 << 10) | (0x200 << 20)); C(0x33, 0x7FFF)
    C(0x32, (1 << 30) | 0x0FF | (0x300 << 10) | (0x100 << 20)); C(0x33, (1 << 30) | 0x3DEF)
    C(0x30, 0x7FFF | (0x4210 << 16) | (1 << 15)); C(0x31, 0x0421 | (0x1084 << 16))
    C(0x29, 0x001F00C3); C(0x40, 0)
    i = 0
    for rep in range(3):
        for pad in range(0, 16):                     # COLORs before the train: its phase against the clipped job's end
            for fmt in (1, 6, 7):
                t.tri(i, fr + pad, tex=i * 5, big=True); i += 1
                C(0x2A, TEXP_MODE(i % 2, fmt))
                t.tri(i, fr, tex=i * 3); i += 1
                for q in range(pad): C(0x20, (i * 7 + q) & 0x7FFF)
                for q in range(24): C(0x21, (0x1FF - 13 * (i + q)) & 0x3FF | (0x123 << 10) | (0x2AA << 20))
                t.tri(i, fr + 1, tex=i * 7); i += 1
    C(0x41); t.F()
t.save('gxdir_tw')
# ---- gxdir_far: triangles, quads and strips wholly beyond the far plane (z > w), crossing it and inside it, with
# POLYGON_ATTR bit 12 (far-plane crossing: 0 hide, 1 clip) off and on: the trivial reject takes only the wholly-beyond
# ones (the DS drops them either way); a crossing polygon keeps the bit-12 rule (GXENG_FARREJ_MUT drops it)
t = T()
for fr in range(3):
    C = t.C
    C(0x10, 0); C(0x15); C(0x10, 3); C(0x15); C(0x10, 2); C(0x15); C(0x60, 0xBFFF0000)
    for bit12 in (0, 1, 0, 1):
        C(0x29, 0x001F00C0 | (bit12 << 12))
        for prim in (0, 1, 2):
            C(0x40, prim)
            nv = (3, 4, 10)[prim]
            for i in range(12):
                # z of the polygon's vertices: all beyond (1.25..1.75), crossing (0.6 .. 1.6), inside (0.1 .. 0.6)
                case = i % 3
                for v in range(nv if prim == 2 and i == 0 else (nv if prim != 2 else 0)):
                    x = -0.8 + 0.12 * (i % 6) + (0.05 if v & 1 else 0.0) + 0.01 * v
                    y = -0.7 + 0.11 * (i // 6) + 0.4 * fr / 3 + (0.06 if v & 2 else 0.0) + (0.02 * v if prim == 2 else 0)
                    zc = (1.25 + 0.1 * v, 0.6 + 0.35 * v, 0.1 + 0.1 * v)[case] if prim != 2 else (1.5 if v % 3 else 0.7) + 0.02 * i
                    C(0x20, (i * 997 + v * 131) & 0x7FFF)
                    C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(zc))
                if prim == 2: break
            C(0x41)
        # a strip whose vertices all lie beyond far, then one that crosses it
        for zbase in (1.3, 0.8):
            C(0x40, 2)
            for v in range(12):
                x = -0.9 + 0.1 * (v >> 1); y = 0.3 + 0.08 * (v & 1) + 0.1 * bit12
                C(0x23, f16(x) | (f16(y) << 16)); C(0x23, f16(zbase + (0.3 if v % 4 == 3 else 0.0)))
            C(0x41)
    t.F()
t.save('gxdir_far')

# ---- gxdir_testw: POS_TEST and VEC_TEST right after separate polygons (the split's front: a completing vertex takes the
# highest free group, 6 or 7). Their results (POSTEST, 0x278..0x27D) are group 7's words 8-13, whose FX, FY, W1 and W2
# the finish unit's beat store copies: a test must wait for the last polygon's background phase 1 (GXENG_SP_TESTW_MUT
# writes them beside it). Run it under store back-pressure (--poready, --pofin), which stretches the phase's beats
t = T()
for fr in range(4):
    C = t.C
    t.setup(big_t=False)
    C(0x29, 0x001F00C0)
    i = 0
    for rep in range(6):
        for prim in (0, 1):
            C(0x40, prim)
            for tests in ('p', 'v', 'pv', 'vp', 'pp', 'pvp'):
                for pad in range(3):                # 0-2 COLORs (the front's own) between the polygon and the tests
                    t.tri(i, fr + rep, tex=(i * 37) & 0x3FF)
                    if prim == 1:                   # quads: the fourth vertex completes the polygon
                        C(0x22, (i * 11) & 0xFFF); C(0x23, f16(-0.55 + (i % 13) * 0.09) | (f16(-0.45 + ((i // 13) % 11) * 0.09) << 16)); C(0x23, f16(0.3))
                    for _ in range(pad): C(0x20, (i * 977) & 0x7FFF)
                    for k, c in enumerate(tests):
                        if c == 'p': C(0x71, f16(0.1 * (k + 1)) | (f16(-0.2) << 16)); C(0x71, f16(0.25 + 0.01 * i))
                        else: C(0x72, (0x1FF - 8 * k) | ((0x40 + i) & 0x3FF) << 10 | (0x300 << 20))
                    i += 1
            C(0x41)
    t.F()
t.save('gxdir_testw')
print('6 traces')

# ---- gxdir_txi: TEXIMAGE_PARAM in every format and texture mode, one to three in a row, before, between and behind opaque triangles: the
# translucent flag comes from the format alone, the mode from the last one (TX1: TEXP is the only word the token writes)
t = T()
for fr in range(3):
    t.setup(); t.C(0x32, 0x3FF00000 >> 1 & 0x3FFFFFFF); t.C(0x29, 0x001F00C0); t.C(0x40, 0)
    i = 0
    for fmt in range(8):
        for mode in range(4):
            for n in range(1, 4):
                for j in range(n - 1): t.C(0x2A, TEXP_MODE((mode + j + 1) & 3, (fmt + 5 * j + 1 + fr) & 7) ^ (j + 1))
                t.C(0x2A, TEXP_MODE(mode, fmt) ^ (i & 63))
                if i % 4 == 3: t.C(0x2B, i & 0x1FFF)
                t.tri(i, fr, tex=None if i % 5 == 4 else i * 7, normal=mode == 2 or i % 3 == 0, first=('10', 'xy', None)[i % 3], big=i % 11 == 10); i += 1
    t.C(0x41); t.F()
t.save('gxdir_txi')
