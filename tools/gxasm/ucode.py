"""Geometry engine microcode (docs/geometry-engine.md), after melonDS's
GPU3D.cpp. Run `python3 tools/gxasm/ucode.py` to regenerate
rtl/gpu3d/gpu3d_gxu_pkg.sv and rtl/gpu3d/gpu3d_gxrom.sv.

The engine is scalar (gpu3d_gxeng.sv): every state melonDS keeps is a
register-file word here. The assembler (asm.py) checks latencies and pads
with NOPs; nh() marks reads that a routine has scheduled against its own
writes (software pipelining), in the routine's scope().

Conventions:
  - R (the ALU result) is an operand of the next instruction; SETX/LCR/BIT
    read R at issue, the result of the instruction two before, with a NOP
    (or a branch) in between;
  - a MAC at i is visible to ACCX and the divider from i+3 until the next
    MAC lands (one cycle after it would be visible); accumulator flags from
    i+5;
  - X1..X3 are index registers; loop counters that the ALU needs live in
    the register file.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
import asm
import isa
from asm import *

P_ = Prog()
# USORT (gpu3d_gxeng): the polygon sort in microcode (SORT below) instead of gpu3d_gxsort; its own control
# store image, gpu3d_gxrom_us.sv
USORT = os.environ.get("GX_USORT") == "1"
# LUNIT (gpu3d_gxeng, with USORT): the lighting unit gpu3d_gxlight; its own image, gpu3d_gxrom_ul.sv
LUNIT = os.environ.get("GX_LUNIT") == "1"
assert USORT or not LUNIT
# VFIN (gpu3d_gxeng, with LUNIT): the vertex-finish unit gpu3d_gxvfin (final colour, beat words W1-W3 and
# the bounds of VPV's vertices); its own image, gpu3d_gxrom_uv.sv
VFIN = int(os.environ.get("GX_VFIN") or 0)   # 2: VFIN-lite, the colour and beat words only (BVX stays here)
assert LUNIT or not VFIN
# FF (gpu3d_gxeng FF, with USORT, LUNIT and VFIN 1): the geometry redesign (docs/geometry-redesign.md): attribute
# latches beside the register file (CURCOL, TEXC, RAWTC), read with XS = ATR; the dispatcher takes COLOR and
# texture-mode-0 TEXCOORD into them in the DISP clock. Its own image, gpu3d_gxrom_uf.sv
FF = os.environ.get("GX_FF") == "1"
assert USORT and LUNIT and VFIN == 2 or not FF
# PU (FF with LUNIT; docs/geometry-redesign.md "Polygon unit"): gpu3d_gxeng's
# polygon unit keeps VertexNumInPoly, the slot order (TempVertexBuffer), NumConsecutivePolygons' parity and
# the outcodes of the slot groups. The dispatcher enters the transform with X1 = the vertex's slot group; the
# transform's last instruction steps the unit (jc PSTEP), which on a completed polygon latches its slots,
# rotates them and sets X1..X3 to its first three vertices. The cull follows at once; the unit's trivial
# reject (PTRIV) joins it, and the list words (LA, LN, CS, OCM, SA) are written only for polygons the cull
# keeps
PU = FF and LUNIT
# PAR (gpu3d_gxeng PAR; docs/geometry-engine-par.md "Step order"): the FF image with the first PAR GX_PAR steps
# (cumulative, coordinator 2026-11-07); one image per step count, gpu3d_gxrom_up<PAR>.sv, built after FF's with the
# same entry points (SUBV, SV1), so the package is FF's. PAR_MAX: the steps built so far
PAR = int(os.environ.get("GX_PAR") or 0)
PAR_MAX = 3
assert FF or not PAR
# FU (GX_PAR step 3; docs/geometry-engine-par.md 7g): the finish unit gpu3d_gxfu does VPORT's viewport, Z, colour
# words and bounds (jc FRUN, xarg 0) and the header and vertex beats (xarg 1) while the engine waits; the zero-dot
# rule, the sort-table operations (with the unit's key, written to T) and COMMIT stay microcode
FU = PAR >= 3
# MS (gpu3d_gxeng MS; docs/gx-speed-study.md §9): the clip-matrix rebuild on the vector MAC when the projection fits
# (PFIT): lane r holds the position matrix's row r in rows 8-11 (snooped from its writes) and row 12 takes the writes to
# S12 + r; CLIPL runs 20 lane steps, MB = the projection's word (the translation row's in two halves, rows 11 and 12: the
# orthographic extension, whose row 12 = Pos[r][3] << 16 CLIPL writes first when the translation row is beyond 16
# bits); else MROWS as before. Its own image, gpu3d_gxrom_up<PAR>m, beside the PAR image (which it leaves
# byte-identical: CLIPL is appended, CLIPUPD's first word only gains the jc)
MS = os.environ.get("GX_MS") == "1"
assert PAR == PAR_MAX or not MS
# CM (gpu3d_gxeng PU_CM, the split only; engine31 step 2 of the gap roadmap): COMMIT in the polygon unit. One
# instruction (out NPNV with xsh 1) has the unit count the polygon and its vertices and choose the next strip polygon's
# reused pair (NumPolygons, NumVertices, LSREUSE, SLOT 4/5 in its registers, from its snoops of LA, LN, CS and POOL);
# the overflow tests and the swap read NP and NV + LN from it (pu PU_NP, PU_NVLN). Its own image,
# gpu3d_gxrom_up<PAR>mc, beside MS's (the entry points as FF's)
CM = os.environ.get("GX_CM") == "1"
assert MS or not CM
CUP = CM and not os.environ.get("GX_CUP_OLD")     # NOENT's service runs CLIPUPD for a vertex the front holds (gpu3d_gxeng CUP)
EFIN = CM and not os.environ.get("GX_EFIN_OLD")   # the finish unit's phase 0 beside the polygon's overflow tests
# BEGT (gpu3d_gxeng BEGF): a BEGIN the front takes (separate polygons after separate polygons, none open) sets the polygon
# unit's mode and the lighting unit's light mask itself and queues a token for handler 39: BEGT, BEGIN's CATTR and TRA alone,
# in order with the polygon jobs (the jobs read them; PMODE, VLIM, VRST, VNIP, NCONS, LSREUSE and CURSLOT are the unit's)
BEGT = CM and not os.environ.get("GX_BEGT_OLD")
# SWS: the list a SWAP_BUFFERS ends is sorted as the SWAP_BUFFERS before it said (bit 0, manual sort), like its polygons' depths
# (bit 1): the DS takes the parameter for the commands after it (R209; cap3d `shadow`, v1 against v3). GX_SWS_OLD: as melonDS, its own
SWS = CM and not os.environ.get("GX_SWS_OLD")
# FBS (gpu3d_gxeng FBS): the finish unit's words (W, FX, FY, FZ, W1-W3) live in its beat store alone, never in the register
# file: the zero-dot rule is the unit's (the key's bit 31), and a clipped strip polygon's copies (COPYV) take the vertex
# words only (the unit keeps the slot groups themselves in its list). Its own image, gpu3d_gxrom_up<PAR>mf, beside CM's
FBS = CM and os.environ.get("GX_FBS") == "1"
# VMM (gpu3d_gxeng VMM): MTX_MULT_4x4 (affine), 4x3 and 3x3 on the vector MAC, in place: lane r holds the parameter
# matrix's row r in rows 16-18 (written as the parameters are collected), MB is the current matrix's word, one column a
# 6-clock body (3x3: 5); MTX_IDENTITY and MTX_LOAD in mode 2 write both matrices in one pass (PAIR). MFIT: the current
# matrix's rows 0-2 within 16 bits, else the scalar products as before. Its own image, gpu3d_gxrom_up<PAR>mv, FBS's plus
# code at its end and other table slots
VMM = FBS and os.environ.get("GX_VMM") == "1"
# CLU (gpu3d_gxeng CLU): the clip unit (gpu3d_gxclip) clips the list while the microcode waits at jc CLW: no clip, copy,
# segment, mask or trivial-reject code here (PTRIV at the cull rejects those). Its own image, gpu3d_gxrom_up<PAR>ml
CLU = VMM and os.environ.get("GX_CLU") == "1"
# CULU (gpu3d_gxeng CULU): the cull unit (gpu3d_gxcull) has decided a polygon token's facing before its job starts: the job goes on
# with the list words alone, or ends (the cull here serves the vertices the microcode steps). Its own image, gpu3d_gxrom_up<PAR>mu
CULU = CLU and os.environ.get("GX_CULU") == "1"
# TV (gpu3d_gxeng TG3): the front makes the texture coordinates of mode 3 too, so no vertex reaches the microcode: no vertex handler,
# transform, polygon step or cull here, and only the words the hardware can enter (TV_ROOTS, below) are kept, equal ones once, in
# 1,024 words (asm.py compact). Its own image, gpu3d_gxrom_up<PAR>mt
TV = CULU and os.environ.get("GX_TG3") == "1"
LFU = FBS and os.environ.get("GX_LFU") == "1"     # the viewport words as gpu3d_gxfin takes them
# M32 (gpu3d_gxeng M32; TV's image with LFU's words): the lanes multiply 32-bit words, so every matrix command and the clip matrix are lane
# products whatever the words are, and lane 0 is not the scalar MAC. Its own image, gpu3d_gxrom_up<PAR>mx
M32 = TV and LFU and os.environ.get("GX_M32") == "1"
_mute = False                          # code of the clip in microcode: not in CLU's image
FF_VM = True
P_.precise_ret = USORT                 # asm.py: the USORT image takes the exact return sites (fewer hazard NOPs)


def I(*parts):
    if _mute:
        return
    f = sys._getframe(1)
    while f.f_code.co_filename == __file__ and f.f_code.co_name not in ("<module>",) and f.f_back and \
            f.f_back.f_code.co_filename == __file__ and f.f_code.co_name in ("setx_from", "copy16", "nops", "waitd", "waito"):
        f = f.f_back
    P_.ins(*parts, where=f"ucode.py:{f.f_lineno}")


def L(name):
    if _mute:
        return
    P_.label(name)


_n = [0]


def u(stem):
    _n[0] += 1
    return f"{stem}_{_n[0]}"


def scope(name):
    P_.scope = name


def xrange(k, lo=None, hi=None):
    """index register k holds values in [lo, hi) from here on (None: unknown);
    the hazard check uses it for the register-file words an access can touch"""
    if lo is None:
        P_.xr.pop(k, None)
    else:
        P_.xr[k] = (lo, hi)


def xclear():
    P_.xr.clear()


def nops(k):
    for _ in range(k):
        I()


def waitd():
    lb = u("wd")
    L(lb)
    I(jc("DBUSY", lb))


def askd():
    """LFU: ask for the divider before a division: it may be at work on a vertex (gpu3d_gxfin's rows). The first look only asks, so this takes
    two clocks at least (nh() on the division: the assembler counts one)"""
    lb = u("ad")
    L(lb)
    I(jc("DBUSY", lb))


def waito():
    lb = u("wo")
    L(lb)
    I(jc("OBUSY", lb))


def d1():
    """the end of a handler: FF dispatches here (an instruction with no other effect, or an idempotent one:
    the dispatch stays on it while the hardware takes COLOR, TEXCOORD or NORMAL); else through D1"""
    return disp(NOENT) if FF else jmp("D1")


def ld(a, x=0, fl=False):
    """R = RF[a + Xx] (port A)"""
    return (ra(a, x), op("PASSX", "QA", fl=fl))


def ldb(a, x=0, fl=False):
    """R = RF[a + Xx] (port B)"""
    return (rb(a, x), op("OR", "ZERO", "QB", fl=fl))


def li(v, fl=False):
    return op("OR", "ZERO", v, fl=fl)


def setx_from(a, k, ax=0):
    """X[k] = RF[a + X[ax]]"""
    I(*ld(a, ax))
    I()
    I(setx(k))


# ---------------------------------------------------------------- RF layout
PROJ, POS, VEC, TEX, CLIP, IDENT, TMP = 0x000, 0x010, 0x020, 0x030, 0x040, 0x050, 0x060
PARAM, PR3, PROJST, TEXST = 0x080, 0x0A0, 0x0B0, 0x0C0
LIGHT = 0x100                          # 16 words per light
LDIR, LRECIP, LCOL, LDL, LSL, LAL = 0, 3, 4, 7, 10, 13
SHIN = 0x180                           # 128 bytes, one per word
GRP = 0x200                            # 32 vertex groups of 16 words
POSST, VECST = 0x400, 0x600
# vertex group words: Position[0..3], Color[0..2], W24 = Position[3] & 0xFFFFFF
# (from the viewport on), TexCoords[0..1], FinalPosition x/y, the vertex
# beat's pre-packed colour/texcoord words W1..W3, FinalZ (before the
# viewport the outcode flags)
G_P, G_C, G_W, G_T, G_FX, G_FY, G_W1, G_W2, G_W3, G_FZ = 0, 4, 7, 8, 10, 11, 12, 13, 14, 15
NSLOTGRP = 8                           # groups 0..7: slots; 8..31: clipping (16..31 for the box test)
assert PARAM == PARAM_BASE


def grp(g):
    return GRP + 16 * g


class Alloc:
    def __init__(self, *ranges):
        self.free = [list(r) for r in ranges]

    def __call__(self, n=1):
        for r in self.free:
            if r[1] - r[0] >= n:
                a = r[0]
                r[0] += n
                return a
        raise ValueError("out of variable space")


V = Alloc((0x0D0, 0x100), (0x140, 0x180), (0x070, 0x080), (0x278, 0x280))
MMODE, PMODE, PATTR, CATTR, TEXP, TEXM, TEXPAL, PSP = (V() for _ in range(8))
VNIP, NCONS, VLIM, VRST, SORTM, FATTR, NP, NV = (V() for _ in range(8))   # (SORTM: the FATTR before the last SWAP_BUFFERS)
CURSLOT, USETAB, TRT, TRA, LSREUSE, CS, LN, OCANY = (V() for _ in range(8))
OCFAR, POOL, FACING, KT, KB, WOR, DEG, WSL = (V() for _ in range(8))
WSR, LI, LCNT, ATT, NUM, NNUM, DEN, KSH = (V() for _ in range(8))
ZWAIT, ZX, ZY, TS, DV, IDXB, WS, ZM = (V() for _ in range(8))
KIND, SRCM, ROWS, VECOK, SRCB, DSTB, SG, SGM = (V() for _ in range(8))
CURV, CURCOL, RAWTC, TEXC, NRM, NT = V(3), V(3), V(2), V(2), V(3), V(3)
# FF: the attribute latches by index (gpu3d_gxeng at_*); the dispatcher writes them without these words, so
# every reader of a latched word reads the latch (XS = ATR)
ATR_ADDR.extend([CURCOL, CURCOL + 1, CURCOL + 2, TEXC, TEXC + 1])
# FF: the vector MAC's lanes: CLIP + 4 row + lane (rows 0-3), TEX + 4 k + lane (lanes 0, 1: rows 4-6),
# RawTexCoords << 12 (lanes 0, 1: row 7) (gpu3d_gxeng g_vx); CurVertex's latch (MB3)
VM_ADDR.extend(list(range(CLIP, CLIP + 16)) + [TEX + 4 * k + c for k in range(3) for c in range(2)] + [RAWTC, RAWTC + 1])
CURV_ADDR.extend([CURV, CURV + 1, CURV + 2])
if M32:                                # ... and the position matrix and the parameters, which its image multiplies on the lanes alone
    asm.VM_OWN = True
    VM_ADDR.extend([*range(POS, POS + 16), *range(PARAM, PARAM + 16)])
# PU: the polygon unit's registers (XS = ATR, xsh PU_XSH, the register's index as the immediate; gpu3d_gxeng pu_q)
PU_LA, PU_LN, PU_CS, PU_OCM, PU_SA, PU_NCONS, PU_CUR = 0, 4, 5, 6, 7, 8, 9
PU_FAC = 12                             # CULU: the verdict's FACING
PU_NP, PU_NVLN = 10, 11                # CM: NumPolygons; NumVertices + LN


def cmt():
    """CM: the polygon unit commits the polygon (out NPNV with xsh 1; gpu3d_gxeng PU_CM)"""
    return {"out": E["O"]["NPNV"], "xsh": 1}


def pu(k, fl=False):
    """R = the polygon unit's register k (PU)"""
    return op("PASSX", ("ATR", PU_XSH), k, fl=fl)
MDIF, MAMB9, MSPE, MEMI, VB = V(3), V(3), V(3), V(3), V(3)
VP = V(4)                              # Viewport[0], [3], [4], [5]
VP0, VP3, VP4, VP5 = VP, VP + 1, VP + 2, VP + 3
SLOT = V(6)                            # TempVertexBuffer[0..3], reuse 0/1: group bases
LA, LB = V(10), V(10)                  # clip lists (group bases)
LDD, LSH = V(4), V(4)                  # per light: diffdot, shine level
POSTEST = V(6)                         # POS_TEST results, then VEC_TEST (reads of 0x620..)
VECTEST = POSTEST + 4
T = TMP                                # temporaries outside the matrix products
S12 = TMP + 12                         # MS: CLIPL's Pos[r][3] << 16 (S12 + r, lane r's row 12); the matrix products'
                                       # row 3 otherwise (TMP's last row: dead between the matrix commands)
SN, SK, SO, SUM = T + 8, T + 9, T + 10, T + 11   # USORT: the sort's (at a swap, between commands)
T2 = PR3                               # more temporaries (REALIGN rewrites all of PR3)
BOXV = grp(6)                          # box test: 8 corners of (x, y, z), then x0 y0 z0 x1 y1 z1
BOXC = BOXV + 24

NOENT = "NOENT"

# ======================================================================
# handler table (hidx in gpu3d_gxeng.sv)
# ======================================================================
HT = {0x00: 0}
for c in range(0x10, 0x1D): HT[c] = c - 0x10 + 1
for c in range(0x20, 0x2C): HT[c] = c - 0x20 + 14
for c in range(0x30, 0x35): HT[c] = c - 0x30 + 26
HT[0x40], HT[0x41], HT[0x50], HT[0x60] = 31, 32, 33, 34
for c in range(0x70, 0x73): HT[c] = c - 0x70 + 35


def table(c, *parts):
    P_.org(HT[c])
    I(*parts)


table(0x00, disp(NOENT))
table(0x10, op("AND", "P", 3), w(MMODE), jmp("D1"))
if CULU:                               # (the handlers with the mode from the dispatcher, at the image's end)
    table(0x11, jmp("PUSHV"))
    table(0x12, op("PASSX", "P") if TV else op("SHL", "P", 26), jmp("POPV"))      # (TV: PSP - the offset is taken mod 64)
    table(0x13, op("SHL", "P", 4), jmp("STOREV"))
    table(0x14, op("SHL", "P", 4), jmp("RESTV"))
else:
    table(0x11, jmp("PUSH"))
    table(0x12, jmp("POP"))
    table(0x13, jmp("STORE"))
    table(0x14, jmp("RESTORE"))
# FF: handlers whose first instruction reads no register-file word start in their table slot (a fixed block:
# no padding), saving the jump: the MATOP entries and the vertex commands that take their parameter as P
MATOPS = {0x15: ("IDENTH", 0, "IDENT", 4, 1), 0x16: ("LOAD44", 0, "PARAM", 4, 1), 0x18: ("MUL44", 1, "PARAM", 4, 1),
          0x1B: ("SCALE", 2, None, 4, 0), 0x1C: ("TRANS", 3, None, 4, 1)}


MDIRECT = True                         # FF: these commands' own handlers (mdisp) instead of MATOP's decode


def matop_val(kind, src=0, rows=4, vecok=1):
    return kind | rows << 2 | vecok << 5 | src << 6


def tab_matop(c):
    n, kind, src, rows, vecok = MATOPS[c]
    if VMM and c in (0x15, 0x16, 0x18) or CULU and c in (0x1B, 0x1C):
        table(c, jmp(n + "V"))
    elif FF and MDIRECT:
        table(c, jmp(n + "F"))
    elif FF:
        table(c, li(matop_val(kind, {"IDENT": IDENT, "PARAM": PARAM, None: 0}[src], rows, vecok)), w(KIND), jmp("MATOP"))
    else:
        table(c, jmp(n))


tab_matop(0x15)
tab_matop(0x16)
table(0x17, jmp("LOAD43V" if VMM else "LOAD43"))
tab_matop(0x18)
table(0x19, jmp("MUL43V" if VMM else "MUL43"))
table(0x1A, jmp("MUL33V" if VMM else "MUL33"))
tab_matop(0x1B)
tab_matop(0x1C)
table(0x20, jmp("COLOR"))
table(0x21, jmp("NORMAL"))
table(0x22, jmp("TEXCOORD"))
table(0x23, jmp("VTX16"))
if FF:
    table(0x24, op("SHL", "P", 22), jmp("VTX10b"))
    table(0x25, op("SX16", "P"), w(CURV), jmp("VTXXYb"))
    table(0x26, op("SX16", "P"), w(CURV), jmp("VTXXZb"))
    table(0x27, op("SX16", "P"), w(CURV + 1), jmp("VTXYZb"))
    table(0x28, op("SHL", "P", 22), jmp("VTXDIFFb"))
else:
    table(0x24, jmp("VTX10"))
    table(0x25, jmp("VTXXY"))
    table(0x26, jmp("VTXXZ"))
    table(0x27, jmp("VTXYZ"))
    table(0x28, jmp("VTXDIFF"))
table(0x29, op("PASSX", "P"), w(PATTR), jmp("D1"))
table(0x2A, jmp("TEXPARAM"))
table(0x2B, op("AND", "P", 0x1FFF), w(TEXPAL), jmp("D1"))
table(0x30, jmp("DIFAMB"))
table(0x31, jmp("SPEEMI"))
table(0x32, jmp("LIGHTVEC"))
table(0x33, jmp("LIGHTCOL"))
table(0x34, jmp("SHININESS"))
table(0x40, jmp("BEGIN"))
table(0x41, disp(NOENT))
if SWS:
    table(0x50, jmp("SWAPE"))
else:
    table(0x50, op("AND", "P", 3), w(FATTR), jmp("SWAP"))
table(0x60, jmp("VIEWPORT"))
table(0x70, jmp("BOXTEST"))
table(0x71, jmp("POSTEST"))
table(0x72, jmp("VECTEST"))
for k in range(38):
    if k not in HT.values():
        P_.org(k)
        I(disp(NOENT))                 # commands without a handler
P_.org(38)                             # DISP after absorbing a parameter (gpu3d_gxeng.sv)
I(disp(NOENT))
if BEGT:
    P_.org(39)                         # the front's BEGIN token (gpu3d_gxeng BEGF: handler 39)
    I(jmp("BEGT"))

# ======================================================================
# reset (40): clear the register file, identity matrices, constants
# ======================================================================
P_.org(40, fixed=False)
L("RESET")
I(li(0), setxi(1, 0))
I(lci(0))
I(call("RCLR"))
if TV:                                 # (8 words a pass and four rounds: LC is 0, 64 passes, again after each)
    for k in range(3):
        I(call("RCLR"))
else:
    I(lci(0))
    I(call("RCLR"))
I(li(0x1000), setxi(1, 0))
if TV:                                 # (the diagonals of the six matrices from 0 on, in as many clocks: the clip matrix's, which is
    assert sorted((PROJ, POS, VEC, TEX, CLIP, IDENT)) == [16 * k for k in range(6)]      # dirty from here on, among them)
    I(lci(6))
    L("RSTI")
    for k in (5, 5, 5):
        I(w(0, 1), addx(1, k))
    I(w(0, 1), addx(1, 1), djnz("RSTI"))
else:
    I(lci(4))
    L("RSTI")
    for m in (IDENT, PROJ, POS, VEC, TEX):
        I(w(m, 1))
    I(addx(1, 5), djnz("RSTI"))
I(li(0xFFF))
for k in range(3):
    I(w(CURCOL + k))
if not TV:                             # (TV: the polygon unit's own; nothing reads these words, nor the reused pair's slots 4 and 5)
    I(li(3), w(VLIM))
for k in range(4 if TV else 6):
    I(li(grp(k)), w(SLOT + k))
if not TV:
    I(li(grp(0)), w(CURSLOT))
if USORT:
    # every sort-table entry gets the tag before the reset value of gpu3d_gxeng's (the prefix pass writes
    # all of CT, re-tagging all of BL), then the tag flips without so_done
    I(call("SPRE"))
    I(li(0x100FF), call("SRETAG"))
    I(li(0), sm("SOD"))
I(dirty(1), jmp(NOENT))
L("RCLR")                              # 1,024 words of the register file
for k in range(8 if TV else 16):
    I(w(k, 1))
I(addx(1, 8 if TV else 16), djnz("RCLR"))
I(ret())

L(NOENT)
I(jc("MREQ", "MMIO"))
L("D1")
I(disp(NOENT))

# ======================================================================
# register-file reads: 0x640 clip matrix (sel 0..15), 0x680 vector matrix
# (16..24), 0x620 POS_TEST (25..28), 0x630 VEC_TEST (29, 30)
# ======================================================================
L("MMIO")
I(jnc("DIRTY", "MM2"))
I(call("CLIPUPD"))
if CUP:
    I(jnc("MREQ", "D1"))               # the front's request (gpu3d_gxeng sp_creq): the matrix alone
L("MM2")
I(op("SUB", "MSEL", 16, fl=True))
I(op("SUB", "MSEL", 25))
I(jc("LT", "MMCLIP"))
I(op("SUB", "R", 0, fl=True))          # sel - 25
I()
I(jnc("LT", "MMTEST"))
I(op("SUB", "MSEL", 16), w(T))        # k = sel - 16
I(op("SLT", "R", 3), w(T + 1))         # k < 3
I(op("SUB", "MSEL", 16))
I(op("SLT", "R", 6))                   # k < 6
I(rb(T + 1), op("ADD", "R", "QB"))
I(op("RSUB", "R", 2))                  # row = k / 3
I(rb(T), op("ADD", "R", "QB"))         # vector matrix word 4 row + k % 3 = k + row
I(op("ADD", "R", VEC))
I()
I(setx(1))
I(*ld(0, 1), out("MRES"), jmp("MMEND"))
L("MMCLIP")
I(op("PASSX", "MSEL"))
I()
I(setx(1))
I(*ld(CLIP, 1), out("MRES"), jmp("MMEND"))
L("MMTEST")
I()
I(setx(1))
I(*ld(POSTEST, 1), out("MRES"))
L("MMEND")
nops(2)                                # MRES -> MREQ (the idle loop stays two instructions)
I(jmp(NOENT))

# ======================================================================
# matrices
# ======================================================================
# copy 16 (COPY16) or the first 12 (COPY12) words from X1 to X2
scope("copy")
L("COPY16")
for k in range(15, -1, -1):
    if k == 11:
        L("COPY12")
    I(*ld(k, 1), w(k, 2), nh())
I(ret())
scope(None)

# X3 = X1 * X2 for rows LC..1 (melonDS's m = s*m with s = X1, m = X2);
# 4 MACs per element, the element extracted 3 after its last MAC (the accumulator as of clock t - 3 is
# read at t). Rows run back to back: a row's last element is extracted at the next row's clock 2, which
# also moves X3 on; the first row is peeled, and the last row's element follows its MACs (MREND)
def mrow(prev_last, last):
    for c in range(4):
        for k in range(4):
            parts = [ra(k, 1), rb(4 * k + c, 2), mac("LD" if k == 0 else "ADD", "QA", "QB"), nh()]
            if c >= 1 and k == 2:
                parts += [op("PASSX", "ACCX", sh=12), w(c - 1, 3)]
            if c == 0 and k == 2 and prev_last:
                parts += [op("PASSX", "ACCX", sh=12), w(3, 3), addx(3, 4)]
            if c == 3 and k == 3:
                parts += [addx(1, 4), *last]
            I(*parts)


def mrend():
    nops(2)
    I(op("PASSX", "ACCX", sh=12), w(3, 3), nh())
    I(ret())


scope("mrows")
L("MROWS")
mrow(False, (djnz("MRL"),))            # one row (LC 1): falls through to its end
mrend()
L("MRL")
mrow(True, (djnz("MRL"),))
mrend()
scope(None)

# clip matrix = Pos * Proj (melonDS: ClipMatrix = Proj, then Mult4x4 by Pos)
if not M32:                            # (M32: with its other products, at the image's end)
    L("CLIPUPD")
    I(setxi(1, POS), *((jc("PFIT", "CLIPL"),) if MS else ()))
    I(setxi(2, PROJ))
    I(setxi(3, CLIP))
    I(lci(4), call("MROWS"))
    I(dirty(0), ret())


def mode_dispatch(l0, l3, l2=None):
    """MMODE 0 -> l0, 3 -> l3, 2 -> l2 (when given); mode 1 (and 2) fall through"""
    I(*ld(MMODE))
    I()
    m23 = u("m23")
    I(jc("BIT", m23, bit=1))
    I(jnc("BIT", l0, bit=0))
    m1 = u("m1")
    I(jmp(m1))
    L(m23)
    I(jc("BIT", l3, bit=0))
    if l2:
        I(jmp(l2))
    L(m1)


def copy16(src, dst, n=16):
    I(setxi(1, src))
    I(setxi(2, dst), call("COPY16" if n == 16 else "COPY12"))


# push: proj/tex -> their one stack entry; pos+vec -> stack[PSP & 31], PSP + 1
L("PUSH")
mode_dispatch("PU0", "PU3")
I(*ld(PSP))
I(op("AND", "R", 0x1F))
I(op("SHL", "R", 4), w(T))
I(op("ADD", "R", POSST))
I()
I(setx(2))
if CM:
    I(setxi(1, POS), call("CPYS"))
    I(jmp("PUSHE"))
    nops(3 if CUP else 4)                          # (unreached: the entry points after these handlers keep FF's addresses)
else:
    I(setxi(1, POS), call("COPY16"))
    I(*ld(T))
    I(op("ADD", "R", VECST))
    I()
    I(setx(2))
    I(setxi(1, VEC), call("COPY16"))
L("PUSHE")
I(*ld(PSP))
I(op("ADD", "R", 1))
I(op("AND", "R", 0x3F), w(PSP), jmp("D1"))
L("PU0")
copy16(PROJ, PROJST)
I(d1())
L("PU3")
copy16(TEX, TEXST)
I(d1())

# pop: PSP -= sx6(param), pos+vec <- stack[PSP & 31]
L("POP")
mode_dispatch("PO0", "PO3")
I(op("SHL", "P", 26))
I(op("SAR", "R", 26))
I(rb(PSP), op("RSUB", "R", "QB"))      # PSP - offset
I(op("AND", "R", 0x3F), w(PSP))
L("POPK")                              # R = stack index
I(op("AND", "R", 0x1F))
if FF:
    # both entries' addresses first (a setx reads R two back)
    I(op("SHL", "R", 4))
    I(op("ADD", "R", POSST))
    I(op("ADD", "R", VECST - POSST), w(T))
    I(setx(1))                         # X1 = POSST + 16 index
    if CM:
        I(setxi(2, POS), jmp("CPYR"))
        nops(3)                        # (unreached)
    else:
        I(setxi(2, POS), call("COPY16"))
        I(*ld(T))
        I(setxi(2, VEC))
        I(setx(1), call("COPY16"))     # X1 = VECST + 16 index
else:
    I(op("SHL", "R", 4), w(T))
    I(op("ADD", "R", POSST))
    I()
    I(setx(1))
    I(setxi(2, POS), call("COPY16"))
    I(*ld(T))
    I(op("ADD", "R", VECST))
    I()
    I(setx(1))
    I(setxi(2, VEC), call("COPY16"))
L("DIRTYD")
I(dirty(1), d1())                      # dirty(1) again when the dispatch stays is harmless
L("PO0")
copy16(PROJST, PROJ)
I(jmp("DIRTYD"))
L("PO3")
copy16(TEXST, TEX)
I(d1())

L("STORE")
mode_dispatch("ST0", "ST3")
I(op("AND", "P", 0x1F))
I(op("SHL", "R", 4), w(T))
I(op("ADD", "R", POSST))
I()
I(setx(2))
if CM:
    I(setxi(1, POS), call("CPYS"))
    I(d1())
    nops(8)                            # (unreached; the old copies' hazard waits with them)
else:
    I(setxi(1, POS), call("COPY16"))
    I(*ld(T))
    I(op("ADD", "R", VECST))
    I()
    I(setx(2))
    I(setxi(1, VEC), call("COPY16"))
I(d1())
L("ST0")
copy16(PROJ, PROJST)
I(d1())
L("ST3")
copy16(TEX, TEXST)
I(d1())

L("RESTORE")
mode_dispatch("RE0", "RE3")
I(op("AND", "P", 0x1F), jmp("POPK"))
L("RE0")
copy16(PROJST, PROJ)
I(jmp("DIRTYD"))
L("RE3")
copy16(TEXST, TEX)
I(d1())


# 4x3 parameters -> PR3 (s[3r+c] in row r; column 3 zero, PR3[15] = 0x1000); FF: LD43 writes them into X2
if not FF:
    L("REALIGN")
    for k in range(12):
        I(*ld(PARAM + k), w(PR3 + 4 * (k // 3) + k % 3))
    I(li(0), w(PR3 + 3))
    I(w(PR3 + 7))
    I(w(PR3 + 11))
    I(li(0x1000), w(PR3 + 15), ret())
else:
    xclear()
    xrange(2, PROJ, TEX + 1)           # PROJ, POS, VEC or TEX
    L("LD43")
    for k in range(12):
        I(*ld(PARAM + k), w(4 * (k // 3) + k % 3, 2))
    I(li(0), w(3, 2))
    I(w(7, 2))
    I(w(11, 2))
    I(li(0x1000), w(15, 2), ret())


# matrix commands: KIND 0 copy SRCM, 1 multiply by SRCM (ROWS rows), 2 scale,
# 3 translate; on the mode's matrix, and the vector matrix in mode 2 when VECOK
def matop(name, kind, src=0, rows=4, vecok=1, realign=False):
    if FF and name in [v_[0] for v_ in MATOPS.values()]:
        return                         # in its table slot
    L(name)
    if realign:
        I(call("REALIGN"))
    I(li(kind | rows << 2 | vecok << 5 | src << 6), w(KIND), jmp("MATOP"))


matop("IDENTH", 0, IDENT)
matop("LOAD44", 0, PARAM)
if not FF:
    matop("LOAD43", 0, PR3, realign=True)
matop("MUL44", 1, PARAM, 4)
if not FF:
    matop("MUL43", 1, PR3, 4, realign=True)
    matop("MUL33", 1, PR3, 3, realign=True)
matop("SCALE", 2, vecok=0)
matop("TRANS", 3)

if not (FF and MDIRECT):
    L("MATOP")
    I(ra(KIND), op("SHR", "QA", 6), w(SRCM))
    I(ra(KIND), op("SHR", "QA", 2))
    I(op("AND", "R", 7), w(ROWS))
    I(ra(KIND), op("SHR", "QA", 5), w(VECOK))
    I(*ld(MMODE))
    I()
    I(jc("BIT", "MO23", bit=1))
    I(jnc("BIT", "MO0", bit=0))
    I(setxi(2, POS), call("DOTGT"))
    I(jmp("DIRTYD"))
    L("MO0")
    I(setxi(2, PROJ), call("DOTGT"))
    I(jmp("DIRTYD"))
    L("MO23")
    I(jc("BIT", "MO3", bit=0))
    I(setxi(2, POS), call("DOTGT"))
    I(*ld(VECOK))
    I()
    I(jnc("BIT", "DIRTYD", bit=0))
    I(setxi(2, VEC), call("DOTGT"))
    I(jmp("DIRTYD"))
    L("MO3")
    I(setxi(2, TEX), call("DOTGT"))
    I(d1())

    # one target matrix in X2
    L("DOTGT")
    I(*ld(KIND))
    I()
    I(jc("BIT", "DOT23", bit=1))
    I(jc("BIT", "DOTM", bit=0))
    setx_from(SRCM, 1)
    I(jmp("COPY16"))
    L("DOTM")
    setx_from(SRCM, 1)
    I(setxi(3, TMP))
    I(*ld(ROWS))
    I()
    I(lcr(), call("MROWS"))
    I(setxi(1, TMP))
    I(ra(ROWS), op("SUB", "QA", 3, fl=True))
    I()
    I(jc("Z", "COPY12"))
    I(jmp("COPY16"))
    L("DOT23")
    I(jc("BIT", "TRANSM", bit=0))
    I(jmp("SCALEM"))


if FF:
    # FF: MTX_MULT_4x3 and 3x3 from the parameters (X1 = PARAM, s[3r + k]): s's column 3 is (0, 0, 0, 0x1000)
    # (REALIGN's), so an element of rows 0-2 is 3 MACs and of row 3 (4x3) 3 plus m[3][c] * 0x1000, the same
    # sums; MP43 is row 3, then MP33 rows 0-2 into X3 (TMP), each element extracted 3 after its last MAC.
    # Entered at MP33, the stream's first extraction (row 3's last element, into TMP + 15) is a stale word
    # MUL33 never copies back
    scope("mp")
    ins = []
    ext = []
    for r in (3, 0, 1, 2):
        if r == 0:
            mp33_at = len(ins)
        for c in range(4):
            for k in range(3):
                ins.append([ra(3 * r + k, 1), rb(4 * k + c, 2), mac("LD" if k == 0 else "ADD", "QA", "QB"), nh()])
            if r == 3:
                ins.append([ra(12 + c, 2), mac("ADD", "QA", 0x1000), nh()])
            ext.append((len(ins) - 1 + 3, 4 * r + c))
    while len(ins) < max(a_ for a_, _ in ext) + 1:
        ins.append([nh()])
    for a_, e_ in ext:
        ins[a_] += [op("PASSX", "ACCX", sh=12), w(e_, 3)]
    ins[-1] += [ret()]
    for i_, parts in enumerate(ins):
        if i_ == 0:
            L("MP43")
        if i_ == mp33_at:
            L("MP33")
        I(*parts)
    scope(None)

    def mulp(name, rows4, load=False):
        """MTX_MULT_4x3 / 3x3 (MTX_LOAD_4x3: load) on the mode's matrix (and the vector matrix in mode 2), as
        MATOP's kinds 1 and 0"""
        L(name)
        m23, m0, m3 = u("p23"), u("p0"), u("p3")

        def tgt(m):
            if load:
                I(setxi(2, m), call("LD43"))
                return
            I(setxi(2, m))
            I(setxi(1, PARAM))
            I(setxi(3, TMP), call("MP43" if rows4 else "MP33"))
            I(setxi(1, TMP), call("COPY16" if rows4 else "COPY12"))
        I(*ld(MMODE))
        I()
        I(jc("BIT", m23, bit=1))
        I(jnc("BIT", m0, bit=0))
        tgt(POS)
        I(jmp("DIRTYD"))
        L(m0)
        tgt(PROJ)
        I(jmp("DIRTYD"))
        L(m23)
        I(jc("BIT", m3, bit=0))
        tgt(POS)
        tgt(VEC)
        I(jmp("DIRTYD"))
        L(m3)
        tgt(TEX)
        if load:
            nops(2)                    # LD43's last TEX words before a dispatch (the transform reads TEX's lanes)
        I(d1())

    def mdisp(name, tgt, vec, cc=False):
        """a matrix command on the mode's matrix (and the vector matrix in mode 2 when vec), as MATOP: tgt(m)
        emits the work on matrix m"""
        L(name)
        m23, m0, m3 = u("q23"), u("q0"), u("q3")
        if not cc:
            I(*ld(MMODE))
            I()
        cc = "DSR" if cc else "BIT"    # (CULU: DSR tests the dispatcher's copy of the mode, gpu3d_gxeng cu_mm)
        I(jc(cc, m23, bit=1))
        I(jnc(cc, m0, bit=0))
        tgt(POS)
        I(jmp("DIRTYD"))
        L(m0)
        tgt(PROJ)
        I(jmp("DIRTYD"))
        L(m23)
        I(jc(cc, m3, bit=0))
        tgt(POS)
        if vec:
            tgt(VEC)
        I(jmp("DIRTYD"))
        L(m3)
        tgt(TEX)
        nops(2)                        # its last TEX words before a dispatch (the transform reads TEX's lanes)
        I(d1())

    def t_call(r):
        return lambda m: I(setxi(2, m), call(r))

    def t_copy(src):
        def f(m):
            I(setxi(1, src))
            I(setxi(2, m), call("COPY16"))
        return f

    def t_mul44(m):
        I(setxi(2, m))
        I(setxi(1, PARAM))
        I(setxi(3, TMP))
        I(lci(4), call("MROWS"))
        I(setxi(1, TMP), call("COPY16"))

    xclear()
    mulp("MUL43", True)
    mulp("MUL33", False)
    mulp("LOAD43", True, load=True)
    mdisp("SCALEF", t_call("SCALEM"), False)
    mdisp("TRANSF", t_call("TRANSM"), True)
    mdisp("IDENTHF", t_copy(IDENT), True)
    mdisp("LOAD44F", t_copy(PARAM), True)
    mdisp("MUL44F", t_mul44, True)


L("SCALEM")
if True:
    """rows 0..2 of X2: m[4r+c] = (s[r] m[4r+c]) >> 12"""
    scope("scale")
    for e in range(15):
        parts = [nh()]
        if e < 12:
            parts += [ra(PARAM + e // 4), rb(e, 2), mac("LD", "QA", "QB")]
        if e >= 3:
            parts += [op("PASSX", "ACCX", sh=12), w(e - 3, 2)]
        I(*parts)
    scope(None)
    I(ret())


L("TRANSM")
if True:
    """X2: m[12+c] = (0x1000 m[12+c] + sum_k s[k] m[4k+c]) >> 12"""
    scope("trans")
    for c in range(4):
        I(ra(12 + c, 2), mac("LD", "QA", 0x1000), nh())
        for k in range(3):
            parts = [ra(PARAM + k), rb(4 * k + c, 2), mac("ADD", "QA", "QB"), nh()]
            if c >= 1 and k == 1:       # 3 after the last MAC of c - 1
                parts += [op("PASSX", "ACCX", sh=12), w(12 + c - 1, 2)]
            I(*parts)
    I()
    I()
    I(op("PASSX", "ACCX", sh=12), w(15, 2), nh())
    scope(None)
    I(ret())



# ======================================================================
# colour, texture coordinates, polygon attributes, viewport, swap
# ======================================================================
L("COLOR")
for k, sh in enumerate((12, 7, 2)):
    I(op("SHL", "P", sh))
    I(op("AND", "R", 0x1F000))
    I(op("OR", "R", 0xFFF), w(CURCOL + k), *((jmp("D1"),) if k == 2 else ()))

# TexCoords = RawTexCoords, or in mode 1 (Raw0 T0 + Raw1 T4 + T8 + T12) >> 12
L("TEXCOORD")
I(op("SX16", "P"), w(RAWTC))
I(op("SAR", "P", 16), w(RAWTC + 1))
I(ra(TEXM), op("SUB", "QA", 1, fl=True))
I(op("SX16", "P"), w(TEXC))
I(op("SAR", "P", 16), w(TEXC + 1), jnc("Z", "D1"))
# the two products back to back: the accumulator as of clock t - 3 is read at t, so c = 0's sum
# (MACs 0..3) is read at 6 while c = 1's MACs (4..7) run, and c = 1's at 10
scope("tc1")
ins = [[nh()] for _ in range(12)]
for c in range(2):
    b = 4 * c
    ins[b] += [ra(RAWTC), rb(TEX + c), mac("LD", "QA", "QB")]
    ins[b + 1] += [ra(RAWTC + 1), rb(TEX + 4 + c), mac("ADD", "QA", "QB")]
    ins[b + 2] += [ra(TEX + 8 + c), mac("ADD", "QA", 1)]
    ins[b + 3] += [ra(TEX + 12 + c), mac("ADD", "QA", 1)]
    ins[b + 6] += [op("PASSX", "ACCX", sh=12)]
    ins[b + 7] += [op("SX16", "R"), w(TEXC + c)] + ([jmp("D1")] if c == 1 else [])
for parts in ins:
    I(*parts)
scope(None)

# translucent texture formats 1 and 6
L("TEXPARAM")
I(op("PASSX", "P"), w(TEXP))
I(op("SHR", "P", 30), w(TEXM))
I(op("SHR", "P", 26))
I(op("AND", "R", 7))
I(op("XOR", "R", 1), w(T))             # f ^ 1
I(op("XOR", "R", 7))                   # f ^ 6
I(op("SLT", "R", 1), w(T + 1))         # f == 6
I(ra(T), op("SLT", "QA", 1))           # f == 1
I(rb(T + 1), op("OR", "R", "QB"), w(TRT), jmp("D1"))

# BEGIN_VTXS: PolygonMode, VertexNumInPoly 0, no last strip polygon,
# CurPolygonAttr = PolygonAttr; translucent polygon alpha 1..30
L("BEGIN")
I(op("AND", "P", 3), w(PMODE))
I(op("AND", "R", 1))
I(op("ADD", "R", 3), w(VLIM))          # 3, 4, 3, 4
I(op("AND", "P", 2), w(VRST))          # 0, 0, 2, 2
I(li(0), w(VNIP))
I(w(NCONS))
I(w(LSREUSE))
I(*ld(SLOT), w(CURSLOT))
I(*ld(PATTR), w(CATTR))
I(op("SHR", "R", 16))
I(op("AND", "R", 0x1F), w(T))          # alpha
I(op("SLT", "R", 31), w(T + 1))        # alpha < 31
I(rb(T), op("SLT", "ZERO", "QB"))      # 0 < alpha
I(rb(T + 1), op("AND", "R", "QB"), w(TRA), jmp("D1"))

L("VIEWPORT")
I(op("AND", "P", 0xFF), w(VP0))                # x0
I(op("SHR", "P", 16))
I(op("AND", "R", 0xFF))                        # x1
I(rb(VP0), op("SUB", "R", "QB"))
I(op("ADD", "R", 1))
I(op("AND", "R", 0x1FF), w(VP4))               # width
if LFU:
    # gpu3d_gxfin's words: VP3 + VP5 (FY = (Y + W) * -VP5 / 2W + VP3 + VP5) and -VP5
    I(op("SHR", "P", 8))
    I(op("AND", "R", 0xFF))
    I(op("RSUB", "R", 192))
    I(op("AND", "R", 0xFF), w(VP3))            # (192 - y0) & 0xFF
    I(op("SHR", "P", 24))
    I(op("RSUB", "R", 191))
    I(op("AND", "R", 0xFF))                    # (191 - y1) & 0xFF
    I(rb(VP3), op("RSUB", "R", "QB"))
    I(op("AND", "R", 0xFF))                    # height
    I(op("RSUB", "R", 0), w(VP5), jmp("D1"))
else:
    I(op("SHR", "P", 24))
    I(op("RSUB", "R", 191))
    I(op("AND", "R", 0xFF), w(VP3))            # (191 - y1) & 0xFF
    I(op("SHR", "P", 8))
    I(op("AND", "R", 0xFF))
    I(op("RSUB", "R", 191))
    I(op("AND", "R", 0xFF))                    # (191 - y0) & 0xFF
    I(rb(VP3), op("SUB", "R", "QB"))
    I(op("ADD", "R", 1))
    I(op("AND", "R", 0xFF), w(VP5), jmp("D1")) # height

L("SWAP")
I(jnc("SWAPGO", "SWAP"))
if SWS:
    I()                                    # (the other images have a hazard NOP here: the same addresses after it)
I(*ld(SORTM if SWS else FATTR), out("SWAP"))
if not USORT:
    I(li(0), out("NPNV"), w(NP))
    I(w(NV), jmp("D1"))
else:
    I(*((pu(PU_NP),) if CM else ld(NP)), w(SN))
    I(li(0), out("NPNV"), w(NP))
    I(w(NV))
    I(w(SUM))
    I(call("SPRE"))
    # a late swap (the store still draws the last frame from its order/Y tables) waits for that frame to
    # finish, as the DS keeps rendering the old list until the swap's VBlank (else the store abandons it)
    L("SWWAIT")
    I(jc("SDRAW", "SWWAIT"))
    I(li(0x100FF), call("SWALK"))
    I(*ld(SORTM if SWS else FATTR))
    I()
    I(jnc("BIT", "SW3", bit=0))
    # manual sort: translucent polygons by index, from the last position (SUM: all polygons) down; they
    # take every position the walk gave the translucent buckets
    L("SMAN")
    I(ra(SN), op("SUB", "QA", 1, fl=True), w(SN), sm("RP"))
    I()
    I(jc("N", "SW3"), op("PASSX", "SYB", fl=True))
    I(ra(SUM), op("SUB", "QA", 1))
    I(jnc("N", "SMAN"))
    I(w(SUM), sm("SOW"), jmp("SMAN"))
    L("SW3")
    I(li(1), sm("SOD"), jmp("D1"))

# ======================================================================
# USORT: the polygon sort (gpu3d_gxsort's, in gpu3d_gxeng's sort tables).
# At commit polygon i goes to the front of the list of bucket {t, ytop}
# (BL: head; NX: next) and is counted in bucket {t, ybot} (CT). At the
# swap, CT becomes inclusive prefix sums (each bucket's end), then the
# {t, ytop} buckets are walked from the last down, each list from its last
# polygon, and every polygon takes the position below its {t, ybot}
# bucket's end: the order is (ybot, ytop, index), as gpu3d_gxsort's, filled
# from the top. Manual sort: translucent polygons by index after the
# opaque ones. Bucket and count entries carry a tag that flips at each sort
# instead of being cleared; the walk re-tags every bucket.
# ======================================================================
if USORT:
    # SPRE: CT[b] = {tag, counts of buckets 0..b} for the 512 buckets (K steps through {t, ybot} = K[16], K[15:8])
    L("SPRE")
    I(li(0), w(SK))
    I(li(8), w(SO))
    L("SPO")
    I(lci(0))
    L("SPI")
    I(*ld(SK), sm("RB"))
    I(op("ADD", "R", 0x100), w(SK))
    I(rb(SUM), op("ADD", "SCT", "QB"), w(SUM), sm("WCT"))
    I(djnz("SPI"))
    I(ra(SO), op("SUB", "QA", 1, fl=True), w(SO))
    I()
    I(jnc("Z", "SPO"))
    I(ret())

    # SWALK: the 512 buckets {t, ytop} from R = 0x100FF down (K[16], K[7:0]); each re-tagged
    L("SWALK")
    I(w(SK))
    I(li(8), w(SO))
    L("SWO")
    I(lci(0))
    L("SWB")
    I(*ld(SK), sm("RB"))
    I(op("SUB", "R", 1), w(SK), sm("WBL"))
    I(op("PASSX", "SBL", fl=True), sm("RP"))       # the head (the bucket's last polygon); -1: empty
    I()
    I(jc("N", "SWN"))
    L("SWE")
    I(op("PASSX", "SYB"), sm("RB"))                # its {t, ybot} bucket
    I(op("PASSX", "SNX", fl=True))
    I(op("SUB", "SCT", 1), sm("SOW"))              # the position below the bucket's end
    I(op("PASSX", "SNX"), sm("RP"))
    I(jnc("N", "SWE"))
    L("SWN")
    I(djnz("SWB"))
    I(ra(SO), op("SUB", "QA", 1, fl=True), w(SO))
    I()
    I(jnc("Z", "SWO"))
    I(ret())

    # SRETAG: re-tag the 512 buckets {t, ytop} from R = 0x100FF down
    L("SRETAG")
    I(w(SK))
    I(li(8), w(SO))
    L("SRO")
    I(*ld(SK), lci(0))
    L("SRB")
    I(sm("RB"))
    I(op("SUB", "R", 1), w(SK), sm("WBL"), djnz("SRB"))
    I(ra(SO), op("SUB", "QA", 1, fl=True), w(SO))
    I()
    I(jnc("Z", "SRO"))
    I(ret())

# ======================================================================
# vertices (SubmitVertex)
# ======================================================================
L("VTX16")
I(ra(PARAM), op("SX16", "QA"), w(CURV))        # ExecParams[0], [1]: the PARAM words
I(ra(PARAM), op("SAR", "QA", 16), w(CURV + 1))
I(ra(PARAM + 1), op("SX16", "QA"), w(CURV + 2), jmp("SUBV"))
if not FF:
    L("VTX10")
    I(op("SHL", "P", 22))
L("VTX10b")
I(op("SAR", "R", 16), w(CURV))
I(op("SHL", "P", 12))
I(op("AND", "R", 0xFFC00000))
I(op("SAR", "R", 16), w(CURV + 1))
I(op("SHL", "P", 2))
I(op("AND", "R", 0xFFC00000))
I(op("SAR", "R", 16), w(CURV + 2), jmp("SUBV"))
if not FF:
    L("VTXXY")
    I(op("SX16", "P"), w(CURV))
L("VTXXYb")
I(op("SAR", "P", 16), w(CURV + 1), jmp("SUBV"))
if not FF:
    L("VTXXZ")
    I(op("SX16", "P"), w(CURV))
L("VTXXZb")
I(op("SAR", "P", 16), w(CURV + 2), jmp("SUBV"))
if not FF:
    L("VTXYZ")
    I(op("SX16", "P"), w(CURV + 1))
L("VTXYZb")
I(op("SAR", "P", 16), w(CURV + 2), jmp("SUBV"))
if not FF:
    L("VTXDIFF")
for k, sh in enumerate((22, 12, 2)):
    if k or not FF:
        I(op("SHL", "P", sh))
    if k == 0:
        L("VTXDIFFb")
    I(op("SAR", "R", 22))
    I(rb(CURV + k), op("ADD", "R", "QB"))
    I(op("SX16", "R"), w(CURV + k), *((jmp("SUBV"),) if k == 2 else ()))


def xf_ins(xg, tex):
    """Position = (CurVertex, 1) * clip matrix into group X[xg], with the
    colour and the texture coordinates (tex: texture coordinate mode 3).
    16 MACs, one per cycle; the Position words leave 3 after their last
    MAC, the colour copies use port B in the cycles of the w-term MACs."""
    scope(u("xf"))
    ins = [[nh()] for _ in range(29 if tex else 19)]
    for c in range(4):
        for k in range(4):
            i = 4 * c + k
            if k < 3:
                ins[i] += [ra(CURV + k), rb(CLIP + 4 * k + c), mac("LD" if k == 0 else "ADD", "QA", "QB")]
            else:
                ins[i] += [ra(CLIP + 12 + c), mac("ADD", "QA", 0x1000)]
                if c < 3:
                    ins[i] += ([op("PASSX", atr(CURCOL + c))] if FF else [rb(CURCOL + c), op("OR", "ZERO", "QB")]) + \
                              [w(G_C + c, xg)]
        ins[4 * c + 6] += [op("PASSX", "ACCX", sh=12), w(G_P + c, xg), out("VPOS")]
    if tex:
        # ((x T[c] + y T[4+c] + z T[8+c]) >> 24) + RawTexCoords[c], as s16:
        # one accumulation of Raw << 24 and the three products
        for c in range(2):
            b = 16 + 4 * c
            if FF and FF_VM:
                # RawTexCoords from its latch through R (ins[15] and ins[19] have no ALU operation)
                ins[b - 1] += [op("PASSX", atr(RAWTC + c))]
                ins[b] += [mac("LD", "R", 1 << 24)]
            else:
                ins[b] += [ra(RAWTC + c), mac("LD", "QA", 1 << 24)]
            for k in range(3):
                ins[b + 1 + k] += [ra(CURV + k), rb(TEX + 4 * k + c), mac("ADD", "QA", "QB")]
            ins[b + 6] += [op("PASSX", "ACCX", sh=12)]      # acc >> 24 as s16: bits 24..39 of acc
            ins[b + 7] += [op("SHR", "R", 12)]              # are bits 12..27 of this word
            ins[b + 8] += [op("SX16", "R"), w(G_T + c, xg)]
    else:
        for c in range(2):
            ins[15 + c] += ([op("PASSX", atr(TEXC + c))] if FF else [rb(TEXC + c), op("OR", "ZERO", "QB")]) + \
                           [w(G_T + c, xg)]
    return ins


def xf_ff(xg, tex):
    """FF: the transform on the vector MAC: four steps (clip-matrix rows times CurVertex x, y, z from its
    latch, then 0x1000; MB3), the lanes read out 3 after the last step as Position x, y, z, w, the colour
    and TexCoords copies from the attribute latches in the free ALU slots. tex (texture coordinate mode
    3): a second pass from row 4 (lanes 0 and 1: the texture matrix's columns times x, y, z, then
    RawTexCoords << 12 times 0x1000), read as bits 24..39 (xf_ins's acc >> 24 as s16)"""
    n = 15 if tex else 10
    ins = [[] for _ in range(n)]
    for k in range(4):
        ins[k] += [vmac("VLD" if k == 0 else "VADD", "MB3")]
    for k in range(3):
        ins[k] += [op("PASSX", atr(CURCOL + k)), w(G_C + k, xg)]
    for c in range(4):
        ins[6 + c] += [op("PASSX", vxr(c)), w(G_P + c, xg), out("VPOS")]
    if not tex:
        for c in range(2):
            ins[3 + c] += [op("PASSX", atr(TEXC + c)), w(G_T + c, xg)]
        return ins
    # hand-scheduled (nh): VLDT at 7 changes what the lanes read from 10 on (a lane read at t sees its
    # sum as of t - 3), after Position's last read at 9
    for i in range(3, n):
        ins[i] += [nh()]
    for k in range(4):
        ins[7 + k] += [vmac("VLDT" if k == 0 else "VADD", "MB3")]
    for c in range(2):
        ins[13 + c] += [op("PASSX", vxr(4 + c)), w(G_T + c, xg)]
    return ins


def transform_both(xg):
    """both variants, sharing their first words (the flags of the texture mode test stay set)"""
    a, b = (xf_ff(xg, False), xf_ff(xg, True)) if FF and FF_VM else (xf_ins(xg, False), xf_ins(xg, True))
    sh = 3 if FF and FF_VM else 15
    assert a[:sh] == b[:sh]
    if PU:
        # the texture mode from TEXM's latch (TEX3); the early-start window opens once the transform has
        # read CURCOL (instructions 0-2: VADV's dirty(2)); the last instruction steps the polygon unit and
        # goes to the polygon (SUBP) when it completes one, else to the next command
        for v in (a, b):
            v[3] = v[3] + [dirty(2)]
            v[-1] = v[-1] + [jc("PSTEP", "SUBP")]
    if FF and FF_VM and PU and LUNIT:
        # FF: the lighting unit may still work on this vertex's colour when the transform starts (SUBV no
        # longer waits): TexCoords first (the texture variant writes G_T again at its end), CURCOL after a
        # LBUSY test at the second step (a busy unit: LTW waits, then the rest as below); the early-start
        # window (dirty(2)) after the CURCOL reads
        for v in (a, b):
            for k in range(3):
                v[k] = [p_ for p_ in v[k] if not (isinstance(p_, dict) and p_.get("wa") == G_C + k)]
                v[k] = [p_ for p_ in v[k] if not (isinstance(p_, dict) and p_.get("xs") == E["XS"]["ATR"])]
            v[3] = [p_ for p_ in v[3] if p_ != dirty(2)]
        def strip_alu(parts):
            return [p_ for p_ in parts if not (isinstance(p_, dict) and ("aop" in p_ or "wa" in p_))]
        a = [list(x) for x in a]
        b = [list(x) for x in b]
        for v in (a, b):
            v[3] = strip_alu(v[3]) if v is a else v[3]
            v[4] = strip_alu(v[4]) if v is a else v[4]
        for v in (a, b):
            v[0] += [op("PASSX", atr(TEXC)), w(G_T, xg)]
            v[1] += [op("PASSX", atr(TEXC + 1)), w(G_T + 1, xg)]
            v[2] += [op("PASSX", atr(CURCOL)), w(G_C, xg)]
            v[3] += [op("PASSX", atr(CURCOL + 1)), w(G_C + 1, xg)]
            v[4] += [op("PASSX", atr(CURCOL + 2)), w(G_C + 2, xg)]
            v[5] += [dirty(2)]
        scope(u("xf"))
        I(*a[0])
        I(*a[1], jc("LBUSY", "LTW"))
        for i in range(2, len(a)):
            I(*a[i], *((jc("TEX3", "SV3"),) if i == 2 else ()))
        I(disp(NOENT))
        L("SV3")
        for parts in b[3:]:
            I(*parts)
        I(disp(NOENT))
        L("LTW")                       # the lighting unit's colour: wait, then as from the third step
        I(jc("LBUSY", "LTW"))
        for i in range(2, len(a)):
            I(*a[i], *((jc("TEX3", "SV3"),) if i == 2 else ()))
        I(disp(NOENT))
        scope(None)
        return
    scope(u("xf"))
    for i, parts in enumerate(a):
        I(*parts, *((jc("TEX3" if PU else "Z", "SV3"),) if i == sh - 1 else ()))
    I(disp(NOENT) if PU else jmp("VADV"))
    L("SV3")
    for parts in b[sh:]:
        I(*parts)
    if PU:
        I(disp(NOENT))
    scope(None)


xclear()
xrange(1, GRP, GRP + 512 - 16)
xrange(2, 0, 6)              # SVNEXT: the slot number
L("SUBV")
if PU and LUNIT:
    # the dispatcher set X1 to the vertex's slot group, and goes straight to SV1 when nothing waits (the
    # lighting unit idle, the clip matrix clean, no TEXM write in flight); here R takes it while the
    # lighting unit finishes, again after CLIPUPD (which took X1)
    I(pu(PU_CUR), *(() if FF and FF_VM else (jc("LBUSY", "SUBV"),)))   # CURCOL from the lighting unit (FF: in the transform)
    I(jnc("DIRTY", "SVPU"))
    I(call("CLIPUPD"))
    I(pu(PU_CUR))
    I()
    L("SVPU")
    I(setx(1))
    L("SV1")
    DISP_ENTRY.extend(["SUBV", "SV1"])
elif PU:
    I(jnc("DIRTY", "SVPU"))
    I(call("CLIPUPD"))
    L("SVPU")
    I(pu(PU_CUR))
    I()
    I(setx(1))
    L("SV1")
    DISP_ENTRY.extend(["SUBV", "SV1"])
else:
    if LUNIT:
        I(jc("LBUSY", "SUBV"))         # CURCOL from the lighting unit
    I(jnc("DIRTY", "SVPU"))
    I(call("CLIPUPD"))
    L("SVPU")
    L("SV1")
    I(*ld(CURSLOT))
    I(ra(TEXM), op("SUB", "QA", 3, fl=True))
    I(setx(1))
transform_both(1)

# VertexNumInPoly: a polygon when it reaches VLIM (3 or 4), then VRST (0 or 2)
# X2 = the new VertexNumInPoly and CURSLOT = SLOT[X2] while the comparison's flags settle; a completed
# polygon (falling through) sets CURSLOT again after its rotation (SVNEXT)
def vadv_svsub():
    """VertexNumInPoly and the slot rotation in microcode (without the polygon unit)"""
    L("VADV")
    # LUNIT: dirty(2) opens the early-start window (dirty unchanged): the transform has read CURCOL, and nothing
    # from here to the next DISP writes what the lighting unit reads, so gpu3d_gxeng may start it on a NORMAL
    # at the FIFO head now (docs/geometry-engine.md "Early start")
    I(ra(VNIP), op("ADD", "QA", 1), w(VNIP), *((dirty(2),) if LUNIT else ()))
    I()
    I(rb(VLIM), op("SUB", "R", "QB", fl=True), setx(2))
    I(*ld(SLOT, 2), w(CURSLOT))
    I(jnc("Z", "D1"))

    L("SVSUB")
    # each primitive kind has its own SUBP call, rotation and CURSLOT load: VertexNumInPoly restarts at
    # VRST (0 for separate polygons, 2 for strips), so the next vertex's slot is SLOT[0] or SLOT[2]
    I(*ld(VRST), w(VNIP))
    I(*ld(PMODE))
    I()
    I(jnc("BIT", "SVL", bit=1))            # triangles, quads: no rotation
    I(jc("BIT", "SVQ", bit=0))
    # triangle strip: NumConsecutivePolygons odd: swap TempVertexBuffer[0]/[1]
    # first, then [1] = [2]; even: [0] = [1], [1] = [2] after the polygon
    I(ra(NCONS), op("XOR", "QA", 1), w(NCONS))
    I()
    I(jnc("BIT", "SVTO", bit=0))           # now even: it was odd
    I(call("SUBP"))
    # [0] <- [1] <- [2] <- [0]
    I(*ld(SLOT), w(T))
    I(*ld(SLOT + 1), w(SLOT))
    I(*ld(SLOT + 2), w(SLOT + 1))
    I(*ld(T), w(SLOT + 2))
    I(w(CURSLOT), jmp("D1"))               # R = the new SLOT[2]
    scope("swap")
    L("SVTO")
    I(ra(SLOT), op("PASSX", "QA"), w(SLOT + 1))
    I(rb(SLOT + 1), op("OR", "ZERO", "QB"), w(SLOT), nh())
    I(call("SUBP"))
    # swap [1]/[2]
    I(ra(SLOT + 1), op("PASSX", "QA"), w(SLOT + 2))
    I(rb(SLOT + 2), op("OR", "ZERO", "QB"), w(SLOT + 1), nh())
    I(*ld(SLOT + 2), w(CURSLOT), jmp("D1"))
    L("SVQ")
    # quad strip: swap [2]/[3] first, then [0] = [3], [1] = [2]
    I(ra(SLOT + 2), op("PASSX", "QA"), w(SLOT + 3))
    I(rb(SLOT + 3), op("OR", "ZERO", "QB"), w(SLOT + 2), nh())
    I(call("SUBP"))
    # swap [0]/[3] and [1]/[2]
    I(ra(SLOT), op("PASSX", "QA"), w(SLOT + 3))
    I(rb(SLOT + 3), op("OR", "ZERO", "QB"), w(SLOT), nh())
    I(ra(SLOT + 1), op("PASSX", "QA"), w(SLOT + 2))
    I(rb(SLOT + 2), op("OR", "ZERO", "QB"), w(SLOT + 1), nh())
    I(*ld(SLOT + 2), w(CURSLOT), jmp("D1"))
    scope(None)
    L("SVL")
    I(call("SUBP"))
    I(*ld(SLOT), w(CURSLOT), jmp("D1"))


if not PU:
    vadv_svsub()

# ======================================================================
# polygon submission (SubmitPolygon)
# ======================================================================
D0Y, D2W, D0W, D2Y, D2X, D0X, NX, NY, NZ = (T + k for k in range(9))

xclear()
xrange(1, GRP, GRP + 512 - 16)
xrange(2, GRP, GRP + 512 - 16)
xrange(3, GRP, GRP + 512 - 16)
# FF: SubmitPolygon starts with the outcodes (CULLOK) and rejects a polygon wholly outside one plane before
# the cull (CR4); the cull (SUBPC) then continues at CR5. Exact: such a polygon is rejected after the cull too
# (DOCLIP's trivial reject, or the cull itself), with the same outcome, and the cull reads nothing CULLOK writes
if PU:
    # the polygon unit completed a polygon at the transform's last instruction (PSTEP) and set X1..X3 to
    # its slots 0..2 (as SVSUB would before calling SUBP); the polygon's RET comes back here
    L("SUBP")
    I(call("SUBPC"))
    L("SUBPR")                         # (SPLIT: a polygon token's DISP goes to SUBPC itself, with this as its return)
    I(disp(NOENT))
    L("SUBPC")
    if TV:                             # every job is a token's: CULJOB, two clocks later as from the cull's first words
        I()
        I(jmp("CULJOB"))
else:
    L("SUBPC" if FF else "SUBP")
    I(*ld(SLOT))
    I(*ld(SLOT + 1))
    I(setx(1), *ld(SLOT + 2))              # setx reads R two back: SLOT[0], then [1], then [2]
    I(setx(2))
    I(setx(3))
# d0 = v0 - v1, d2 = v2 - v1 (x, y, w), 32-bit
for dst, xv, comp in ((D0Y, 1, 1), (D2W, 3, 3), (D0W, 1, 3), (D2Y, 3, 1), (D2X, 3, 0), (D0X, 1, 0)):
    I(ra(comp, xv), rb(comp, 2), op("SUB", "QA", "QB"), w(dst),
      *((jc("CLW", "CULJOB", bit=4),) if CULU and dst == D0Y else ()))
# normal X = d0y d2w - d0w d2y, Y = d0w d2x - d0x d2w, Z = d0x d2y - d0y d2x;
# each must fit in s32 (else CULLBIG shifts them), then
# dot = v1x X + v1y Y + v1w Z. Cycles after the first MAC (c0):
#   X: MACs 0, 1; low word at 4; fit checked at 6
#   Y: MACs 2, 3; low word at 6; fit at 8
#   Z: MACs 4, 5; low word at 8; fit at 10; dot MACs 8, 9, 11; flags at 16
scope("cull")
CSP = WOR                              # (EFIN: CS for the finish unit, before the outcome is known; a word FU leaves free)
OCM, SA = OCANY, T2 + 4                 # (as below: the outcode mask of the list; the trivial-reject AND)
# PU: the polygon unit's list words (CR5's) LA and LN go to the register file in the cull's free ALU and write
# slots before its first NFIT branch (CULLBIG rejoins at CULLDOT), OCM in CULLDOT's flag wait (the outcode unit
# has written the last vertex's by then); a rejected polygon's are never read (the box test sets its own)
PUC = PU and FF                        # the list words in the cull's free slots
# EFIN: the finish unit's phase 0 starts at CULLDOT, before the outcome is known (a rejected or clipped polygon's is
# dropped: jc FRUN, bit 2): its list words (LA, LN, CSP) go before the first NFIT branch, OCM with its flags at the end
_c = (lambda k, *a: a) if EFIN else (lambda k, *a: ())
I(ra(D0Y), rb(D2W), mac("LD", "QA", "QB"), *_c(0, pu(PU_LA), w(LA)))          # 0
# PU: wholly outside one plane (clipstart 0): rejected, as CR4 does before the cull (the outcomes agree: such a
# polygon is rejected after the cull too), and before its first NFIT branch. The last vertex's outcodes are
# written 10 clocks after the step (gpu3d_gxeng checks that the outcode unit is idle here)
I(ra(D0W), rb(D2Y), mac("SUB", "QA", "QB"), *((jc("PTRIV", "PREJ"),) if PU else ()), *_c(1, pu(PU_LA + 1), w(LA + 1)))   # 1
I(ra(D0W), rb(D2X), mac("LD", "QA", "QB"), *_c(2, pu(PU_LA + 2), w(LA + 2)))   # 2
I(ra(D0X), rb(D2W), mac("SUB", "QA", "QB"), *_c(3, pu(PU_LA + 3), w(LA + 3)))   # 3
I(ra(D0X), rb(D2Y), mac("LD", "QA", "QB"), op("PASSX", "ACCX"), w(NX), nh())  # 4
I(ra(D0Y), rb(D2X), mac("SUB", "QA", "QB"), nh(), *_c(5, pu(PU_LN), w(LN)))     # 5
I(op("PASSX", "ACCX"), w(NY), jc("NFIT", "CULLBIG"), nh())                    # 6
I(nh(), *((pu(PU_CS), w(CSP)) if EFIN else (pu(PU_LA), w(LA)) if PUC else ()))   # 7
I(ra(0, 2), rb(NX), mac("LD", "QA", "QB"), op("PASSX", "ACCX"), w(NZ),
  jc("NFIT", "CULLBIG"), nh())                                                # 8
I(ra(1, 2), rb(NY), mac("ADD", "QA", "QB"), nh(), *((pu(PU_LA + 1), w(LA + 1)) if PUC and not EFIN else ()))   # 9
I(jc("NFIT", "CULLBIG"), nh(), *((pu(PU_LA + 2), w(LA + 2)) if PUC and not EFIN else ()))  # 10
I(ra(3, 2), rb(NZ), mac("ADD", "QA", "QB"), nh(), *((pu(PU_OCM, fl=True), w(OCM)) if EFIN else (pu(PU_LA + 3), w(LA + 3)) if PUC else ()))   # 11
scope(None)
L("CULLDOT")
if EFIN:
    I(*ld(CATTR), jc("FRUN", "CULLD1", bit=0))
    L("CULLD1")
    I()
    I()
    I()
elif PUC:
    I(pu(PU_LN), w(LN))
    I()
    I(pu(PU_OCM, fl=True), w(OCM))     # CR5's Z test (CS and SA there: the box test's clip reads the last kept polygon's)
    I(*ld(CATTR))
else:
    I(*ld(CATTR))
    I()
    I()
    I()
I(jc("AZ", "CFACE"))                   # dot == 0: facing, kept
I(jc("A63", "CNEG"))
I(jnc("BIT", "PREJ", bit=6))           # dot > 0: needs attr bit 6
I(li(0), w(FACING), jmp("CR5" if FF else "CULLOK"))
L("CNEG")
I(jnc("BIT", "PREJ", bit=7))           # dot < 0: needs attr bit 7
L("CFACE")
I(li(1), w(FACING), jmp("CR5" if FF else "CULLOK"))

# the polygon is not submitted: no last strip polygon; outcome "rejected"
L("PREJ")
I(li(1), out("OC"), *((jc("FRUN", "PREJ1", bit=2),) if EFIN else ()))
L("PREJ1")
I(li(0), w(LSREUSE), ret())

if CULU:
    # a token's job: the list words while the cull unit is at work, then its verdict (jc CLW 5: there, not submitted; 6: there, kept).
    # PTRIV is read 8 clocks after the DISP at the earliest, when the outcode unit is done with the last vertex
    L("CULJOB")
    for k in range(4):
        I(pu(PU_LA + k), w(LA + k), *((jc("CLW", "CULREJ", bit=5),) if k == 0 else ()))
    I(pu(PU_LN), w(LN))
    I(pu(PU_FAC), w(FACING), jc("CLW", "CULKEPT", bit=6))
    I(pu(PU_CS), w(CSP), jc("PTRIV", "PREJ"))
    I(pu(PU_OCM, fl=True), w(OCM), jc("FRUN", "CULWAIT", bit=0))
    L("CULWAIT")
    I(pu(PU_FAC), w(FACING), jc("CLW", "PREJ", bit=5))
    I(jc("CLW", "CR5", bit=6))
    I(jmp("CULWAIT"))
    L("CULKEPT")
    I(pu(PU_CS), w(CSP), jc("PTRIV", "PREJ"))
    I(pu(PU_OCM, fl=True), w(OCM), jc("FRUN", "CULK1", bit=0))
    L("CULK1")
    I(jmp("CR5"))
    # not submitted, before its CS is written: as in PREJ the kill, with no phase 0 to drop here, tells the finish unit that a job ends whose
    # DISP frees slot groups (gpu3d_gxfin jb: else two such jobs let a vertex over one whose record is still to be read)
    L("CULREJ")
    I(li(1), out("OC"), *((jc("FRUN", "CULREJ1", bit=2),) if EFIN else ()))
    L("CULREJ1")
    I(li(0), w(LSREUSE), ret())

# normals that do not fit in s32: shift all three right by 4 until they do
# (k = smallest multiple of 4 with every (n >> k) in s32), with 64-bit values
NXL, NYL, NZL, NXH, NYH, NZH, TOR = (T + 9 + k for k in range(7))
SGN, MH, K32, PT = T2, T2 + 1, T2 + 2, T2 + 3
L("CULLBIG")
# component c's MACs at 3c, 3c + 1; the accumulator as of cycle t - 3 is read at t, so with no MAC at
# 3c + 2 it holds c for two reads, 3c + 4 (low word) and 3c + 5 (high)
scope("cbig")
ins = [[nh()] for _ in range(12)]
if PUC:                                # the list words the cull's later slots would have taken
    for k, i_ in enumerate((0, 1, 2, 3)):
        ins[i_] += [pu(PU_LA + k), w(LA + k)] if not EFIN else [pu(PU_CS), w(CSP)] if k == 0 else []
if CM:                                 # (the low words where the dot reads them: shifted in place below)
    NXL, NYL, NZL = NX, NY, NZ
for c, (a0, b0, a1, b1, lo, hi) in enumerate(((D0Y, D2W, D0W, D2Y, NXL, NXH),
                                              (D0W, D2X, D0X, D2W, NYL, NYH),
                                              (D0X, D2Y, D0Y, D2X, NZL, NZH))):
    ins[3 * c] += [ra(a0), rb(b0), mac("LD", "QA", "QB")]
    ins[3 * c + 1] += [ra(a1), rb(b1), mac("SUB", "QA", "QB")]
    ins[3 * c + 4] += [op("PASSX", "ACCX"), w(lo)]
    ins[3 * c + 5] += [op("PASSX", "ACCX", sh=32), w(hi)]
for parts in ins:
    I(*parts)
scope(None)
if CM:
    # no MABS, K4 or FSH in the engine (gpu3d_gxeng CMX): M = the OR of the high words' magnitudes (hi ^ (hi >> 31)); at
    # least one normal does not fit, so k >= 4, and (t_x | t_y | t_z) >> k == 0 for k >= 4 is M >> (k - 1) == 0. Shift
    # all three by 4 until M >> 3 is 0 (nearly always the first time)
    I(ra(NXH), op("SAR", "QA", 31))
    I(rb(NXH), op("XOR", "R", "QB"), w(SGN))
    I(ra(NYH), op("SAR", "QA", 31))
    I(rb(NYH), op("XOR", "R", "QB"), w(MH))
    I(ra(NZH), op("SAR", "QA", 31))
    I(rb(NZH), op("XOR", "R", "QB"))
    I(rb(SGN), op("OR", "R", "QB"))
    I(rb(MH), op("OR", "R", "QB"), w(MH))
    L("CBSH")
    I(op("SHR", "R", 4 if os.environ.get("GX_CBSH_MUT") else 3, fl=True))   # (GX_CBSH_MUT: the mutant, a bit too few)
    for lo in (NXL, NYL, NZL):
        I(ra(lo), op("SHR", "QA", 4), w(lo))
    for lo, hi in ((NXL, NXH), (NYL, NYH), (NZL, NZH)):
        I(ra(hi), op("SHL", "QA", 28))
        I(rb(lo), op("OR", "R", "QB"), w(lo), *((jc("Z", "CBKDOT"),) if lo == NZL else ()))
    for hi in (NXH, NYH, NZH):
        I(ra(hi), op("SAR", "QA", 4), w(hi))
    I(ra(MH), op("SHR", "QA", 4), w(MH), jmp("CBSH"))
else:
    # t = m >> 31 with m = n ^ (n >> 63) (so m >= 0), by MABS per component; k = smallest multiple of 4 with
    # (t_x | t_y | t_z) >> k == 0 (at most 32), by K4; n >> k (low 32 bits) by FSH
    I(ra(NXL), rb(NXH), op("MABS", "QA", "QB"), w(SGN))
    I(ra(NYL), rb(NYH), op("MABS", "QA", "QB"), w(MH))
    I(ra(NZL), rb(NZH), op("MABS", "QA", "QB"))
    I(rb(SGN), op("OR", "R", "QB"))
    I(rb(MH), op("OR", "R", "QB"))
    I(op("K4", "R"))
    for lo, hi, dst in ((NXL, NXH, NX), (NYL, NYH, NY), (NZL, NZH, NZ)):
        I(ra(lo), rb(hi), op("FSH", "QA", "QB"), w(dst))
L("CBKDOT")
I(ra(0, 2), rb(NX), mac("LD", "QA", "QB"))
I(ra(1, 2), rb(NY), mac("ADD", "QA", "QB"))
I(ra(3, 2), rb(NZ), mac("ADD", "QA", "QB"), jmp("CULLDOT"), *_c(0, pu(PU_OCM, fl=True), w(OCM)))



TRIVM = 0x3B                            # planes the trivial reject tests (not z > w)
OCM, NEWV = OCANY, OCFAR                # outcode mask of the list; new vertices this plane
OCNW, CUR, IDX, BOXF = V(), V(), V(), V()
# trivial reject (the final-colour temporaries are free until the clip is done)
SA = T2 + 4
CLPV = T + 8                            # COMMIT: the polygon was clipped and DSR is set


# outcodes of the vertex in X1 into OCM: bits x>w y>w z>w x<-w y<-w z<-w
xclear()
xrange(1, GRP, GRP + 512 - 16)
scope("ocv")
L("OCV")
I(ra(3, 1), op("RSUB", "QA", 0), w(OCNW))
I(ra(3, 1), rb(0, 1), op("SLT", "QA", "QB"))
I(ra(3, 1), rb(1, 1), op("SLT", "QA", "QB"), mac("LD", "R", 1))
I(ra(3, 1), rb(2, 1), op("SLT", "QA", "QB"), mac("ADD", "R", 2))
I(ra(0, 1), rb(OCNW), op("SLT", "QA", "QB"), mac("ADD", "R", 4))
I(ra(1, 1), rb(OCNW), op("SLT", "QA", "QB"), mac("ADD", "R", 8))
I(ra(2, 1), rb(OCNW), op("SLT", "QA", "QB"), mac("ADD", "R", 16))
I(mac("ADD", "R", 32))
nops(2)
I(rb(OCM), op("OR", "ACCX", "QB"), w(OCM), ret())
scope(None)

# The outcodes of a vertex the transform made come from the hardware outcode unit (gpu3d_gxeng.sv),
# read by group (X1): VOCW the plain bits (as OCV), VOCS the strong ones, comp - w >= 7 or -w - comp >= 7
# (never z > w), 0 unless every coordinate is inside +-2^29. A polygon whose vertices all have one strong
# bit is clipped to nothing: melonDS interpolates a clipped vertex as vin + trunc(d * num / den), the
# truncation is monotone, so a pass over another component loses nothing and a pass over the same one
# (y+ then y-: the component is overwritten by +-w') at most two units, and at most six passes come
# before the last plane; the range keeps melonDS's s32 differences and factors from wrapping.
L("OCVH")
I(rb(OCM), op("OR", "VOCW", "QB"), w(OCM))
I(rb(SA), op("AND", "VOCS", "QB"), w(SA), ret())

# for strips: two original vertices shared with the last strip polygon
# (copied into slots 4, 5 when it was committed) start the vertex list
xclear()
xrange(1, GRP, GRP + 512 - 16)
xrange(2, LA, LA + 10)       # list_loop: the list entry
# The vertices' outcodes (OCVH inline): X1 = the vertex group, its outcodes readable two clocks after the
# setx and held while X1 is; the next vertex's slot is loaded meanwhile (setx reads R two back)
def ocvh_inline(last=()):
    I(rb(SA), op("AND", "VOCS", "QB"), w(SA))
    I(rb(OCM), op("OR", "VOCW", "QB"), w(OCM), *last)       # R = OCM (CR4)


def cullok():
    """the vertex list, its outcodes and (FF) the trivial reject, from the slots (without the polygon unit)"""
    if FF:
        L("SUBP")
    L("CULLOK")
    I(li(0), w(OCM))
    I(li(0x3F), w(SA))
    I(li(grp(NSLOTGRP)), w(POOL))          # clipping takes new vertices from here: moved = clipped (COMMIT)
    I(*ld(LSREUSE))
    I(li(0), w(CS))
    I(jc("BIT", "CR2", bit=0))
    I(*ld(SLOT), w(LA))
    I()
    I(setx(1))                             # X1 = SLOT[0]
    I(*ld(SLOT + 1), w(LA + 1))
    I(rb(OCM), op("OR", "VOCW", "QB"), w(OCM))
    I(rb(SA), op("AND", "VOCS", "QB"), w(SA), setx(1))      # X1 = SLOT[1]
    I()
    ocvh_inline((jmp("CR3"),))
    L("CR2")
    I(li(2), w(CS))
    I(*ld(SLOT + 4), w(LA))
    I(*ld(SLOT + 5), w(LA + 1))
    L("CR3")
    I(*ld(SLOT + 2), w(LA + 2))
    I(*ld(VLIM), w(LN))
    I(op("SUB", "R", 4, fl=True), setx(1))  # Z: a quad (VLIM 4); X1 = SLOT[2]
    I(*ld(SLOT + 3), w(LA + 3))
    I(rb(SA), op("AND", "VOCS", "QB"), w(SA))
    I(rb(OCM), op("OR", "VOCW", "QB"), w(OCM), setx(1))     # X1 = SLOT[3]; R = OCM (CR4)
    I(jnc("Z", "CR4"))
    ocvh_inline()
    L("CR4")
    if FF:
        I(*ld(CS, fl=True))
        I()
        I(jnc("Z", "SUBPC"))                   # clipstart 2: no trivial reject, the cull first
        I(ra(SA), op("AND", "QA", TRIVM, fl=True))
        I()
        I(jnc("Z", "PREJ"))                    # wholly outside one plane: rejected (DOCLIP's test), no cull
        I(jmp("SUBPC"))
        L("CR5")
        I(*ld(OCM, fl=True))
    else:
        I(op("OR", "R", 0, fl=True))       # R = OCM from the last outcode pair


if PU:
    # a polygon the cull keeps: its list words from the polygon unit (CULLOK's: LA, LN, CS, POOL, SA, and OCM
    # in R for the tests below)
    L("CR5")
    if EFIN:
        I(pu(PU_CS), w(CS), jc("Z", "NOCLIPF"))   # wholly inside: no clip (the flags are OCM's, from CULLDOT)
        I(li(grp(NSLOTGRP)), w(POOL), jc("FRUN", "CR5C", bit=2))   # to be clipped: phase 0 dropped
        L("CR5C")
        if CLU:
            # the unit (it starts once no write is in flight): bit 1: nothing is left (the far plane's rule included),
            # or its groups ran out
            I(jc("CLW", "CR5C", bit=0))
            I(jc("CLW", "PREJ", bit=1))
            I(jmp("NOCLIP"))
            _mute = True
        I(pu(PU_SA), w(SA))
        I(*ld(OCM))
    elif PUC:
        I(li(grp(NSLOTGRP)), w(POOL))      # LA, LN, OCM at the cull (CULLDOT); the flags are OCM's
        I(pu(PU_CS), w(CS))
        I(pu(PU_SA), w(SA))
        I(*ld(OCM))                        # R = OCM for the far-plane bit below
    else:
        for k in range(4):
            I(pu(PU_LA + k), w(LA + k))
        I(pu(PU_LN), w(LN))
        I(pu(PU_CS), w(CS))
        I(li(grp(NSLOTGRP)), w(POOL))
        I(pu(PU_SA), w(SA))
        I(pu(PU_OCM, fl=True), w(OCM))
else:
    cullok()
I()
if not EFIN:
    I(jc("Z", "NOCLIP"))
I(jnc("BIT", "DOCLIP", bit=2))         # nothing beyond the far plane
I(*ld(CS, fl=True))
I(*ld(CATTR))
I(jc("Z", "FARCK"))
# clipstart 2: melonDS runs the far-plane rule inside the clipper, which then keeps the reused pair (a polygon
# of 2 vertices); the DS (DSR bit 1, gpu3d_gxeng DS_FARREJ; hwref rand3d run 16) rejects it as for clipstart 0
I(jnc("DSR", "DOCLIP", bit=1))
L("FARCK")
I(jnc("BIT", "PREJ", bit=12))
L("DOCLIP")
# every vertex outside one plane by more than the clip's rounding: the clip is empty, as for LN == 0
# after it; not for clipstart 2, which keeps its first two vertices
I(*ld(CS, fl=True))
I()
I(jnc("Z", "NOTRIV"))
I(ra(SA), op("AND", "QA", TRIVM, fl=True))
I()
I(jnc("Z", "PREJ"))
L("NOTRIV")
if PAR >= 1 and not os.environ.get("GX_PAR_MUT"):
    # VREF: a reused pair (clipstart 2) is copied into groups 4 and 5 as COMMIT did without it (Position[3] = W24),
    # so the clip reads and masks copies, never the slot groups (GX_PAR_MUT=1: the mutant without the copy)
    I(*ld(CS, fl=True))
    I()
    I(jc("Z", "NTCP"))
    I(*ld(LA))
    I(li(grp(4)))
    I(setx(1))                         # R two back: LA[0]
    I(setx(2), call("COPYV"))          # R two back: group 4
    I(*ld(LA + 1))
    I(li(grp(5)))
    I(setx(1))
    I(setx(2), call("COPYV"))
    # (FBS: marked by bit 12, above an address: the finish unit's list keeps the slot groups, which hold their finished words)
    I(li(grp(4) + (0x1000 if FBS else 0)), w(LA))
    I(li(grp(5) + (0x1000 if FBS else 0)), w(LA + 1))
    L("NTCP")
I(li(grp(NSLOTGRP)), w(POOL))
I(li(1), w(ATT))
I(call("CLIP"))
I(*ld(T2 + 13))                        # FARF (defined with the clipper below)
I()
I(jc("BIT", "PREJ", bit=1))            # the clip ran out of pool groups
I(*ld(LN, fl=True))
I()
I(jc("Z", "PREJ"))
_mute = False
# polygon/vertex RAM overflow
if FF:
    L("NOCLIP")
    # as below: the zero-dot test first, then two copies of the overflow tests (a jc reads the newest flags or R
    # made at least two instructions before it, so no other flag write between)
    I(op("XOR", "ZDOT", 0xFFFFFF, fl=True))
    I(*((pu(PU_NP),) if CM else ld(NP)))
    I(op("SUB", "R", 2048, fl=True), jnc("Z", "NCZ"))         # the zero-dot rule may still reject it: NCZ
    I(*((pu(PU_NVLN),) if CM else (ra(NV), rb(LN), op("ADD", "QA", "QB"))))
    I(op("SUB", "R", 6145, fl=True), jnc("LT", "POVF"))        # NP >= 2048
    I(ra(LN), op("XOR", "QA", 4))
    I(op("SLT", "R", 1), jnc("LT", "POVF"))                    # NV + LN > 6144; LN == 4
    I(op("SHL", "R", 1), out("OC"))                            # the outcome now
    I(li(0), w(ZWAIT), jmp("VPORT"))
    L("NCZ")
    I(*((pu(PU_NVLN),) if CM else (ra(NV), rb(LN), op("ADD", "QA", "QB"))))
    I(op("SUB", "R", 6145, fl=True), jnc("LT", "POVF"))
    I(*ld(CATTR))
    I(li(1), w(ZWAIT), jnc("LT", "POVF"))
    I(jnc("BIT", "VPORT", bit=13))
    I(*ld(LN))
    I(op("XOR", "R", 4))
    I(op("SLT", "R", 1))
    I(op("SHL", "R", 1), out("OC"))
    I(li(0), w(ZWAIT), jmp("VPORT"))
if EFIN:
    # EFIN: an unclipped polygon (its list the polygon unit's): the finish unit's phase 0 runs since CULLDOT. From
    # there to VPORTF's wait, or to a drop, the microcode reads no register but CATTR in CULLDOT's word (the unit has the
    # ports), divides nothing and starts no MAC (efin.py). The zero-dot rule reads CATTR: dropped, the old way
    L("NOCLIPF")
    I(op("XOR", "ZDOT", 0xFFFFFF, fl=True))
    I(pu(PU_NP))
    I(op("SUB", "R", 2048, fl=True), jnc("Z", "NCZF"))
    I(pu(PU_NVLN))
    I(op("SUB", "R", 6145, fl=True), jnc("LT", "POVFF" if CLU else "POVF"))        # NP >= 2048
    I(pu(PU_LN))
    I(op("XOR", "R", 4), jnc("LT", "POVFF" if CLU else "POVF"))                    # NV + LN > 6144
    I(op("SLT", "R", 1))
    I(op("SHL", "R", 1), out("OC"))
    I(pu(PU_SA), w(SA))
    I(li(grp(NSLOTGRP)), w(POOL))
    L("VPORTF")                        # VPORT's wait; the outcome is out (no VPDONE): BOUNDS, its first word here
    I(jc("FRUN", "VPORTF", bit=0))
    I(*ld(T), sm("RB"), jmp("BOUNDS1"))
    L("NCZF")
    I(li(grp(NSLOTGRP)), w(POOL), jc("FRUN", "NCZF1", bit=2))
    L("NCZF1")
    I(pu(PU_SA), w(SA), jmp("NOCLIP"))
if not FF:
    L("NOCLIP")
    I(*ld(NP))
    I(op("SUB", "R", 2048, fl=True))
    I(ra(NV), rb(LN), op("ADD", "QA", "QB"))
    I(jnc("LT", "POVF"))                   # NP >= 2048
    I(op("SUB", "R", 6145, fl=True))
    I()
    I(jnc("LT", "POVF"))                   # NV + LN > 6144
    # the outcome now, unless the zero-dot rule may still reject it
    I(op("XOR", "ZDOT", 0xFFFFFF, fl=True))
    I(*ld(CATTR))
    I(jc("Z", "OCNOW"))
    I(li(1), w(ZWAIT))
    I(jnc("BIT", "VPORT", bit=13))
    L("OCNOW")
    I(li(0), w(ZWAIT))
    I(*ld(LN))                             # OCACC inline
    I(op("XOR", "R", 4))
    I(op("SLT", "R", 1))
    I(op("SHL", "R", 1), out("OC"), jmp("VPORT"))
if CLU:
    # DSC (gpu3d_gxeng DSCNT, R218): RAM_COUNT counts a polygon the RAMs have no room for, and a strip goes on after it: the
    # commit, which stores nothing after an out OVF
    L("POVFF")                             # (an unclipped polygon's: POOL is not written yet)
    I(li(grp(NSLOTGRP)), w(POOL))
    L("POVF")
    I(out("OVF"), jnc("DSC", "PREJ"))
    I(li(1), out("OC"), jc("FRUN", "POVC", bit=2))
    L("POVC")
    I(cmt(), ret())
else:
    L("POVF")
    I(out("OVF"), jmp("PREJ"))

# outcome "submitted", quad when it has 4 vertices
L("OCACC")
I(*ld(LN))
I(op("XOR", "R", 4))
I(op("SLT", "R", 1))                   # LN == 4
I(op("SHL", "R", 1), out("OC"), ret())


def bvx():
    I(call("BVX"))


# bounds of the vertex in X1, list index IDX (IDXB = 15 - IDX):
# KT = min(y << 4 | i), KB = max(y << 13 | x << 4 | 15 - i), WOR |= w, DEG |= w == 0
L("BVX")
if True:
    I(ra(G_FY, 1), op("SHL", "QA", 4))
    I(rb(IDX), op("OR", "R", "QB"))
    I(rb(KT), op("MIN", "R", "QB"), w(KT))
    I(ra(G_FY, 1), op("SHL", "QA", 9))
    I(rb(G_FX, 1), op("OR", "R", "QB"))
    I(op("SHL", "R", 4))
    I(rb(IDXB), op("OR", "R", "QB"))
    I(rb(KB), op("MAX", "R", "QB"), w(KB))
    I(ra(G_W, 1), rb(WOR), op("OR", "QA", "QB"), w(WOR))
    I(ra(G_W, 1), op("SLT", "QA", 1))
    I(rb(DEG), op("OR", "R", "QB"), w(DEG), ret())


def list_loop(start_var, body, skip, count=True):
    """for list entries start_var..LN-1: X1 = the vertex (X2 points at it), IDX/IDXB counted"""
    lb = u("ll")
    if count:
        I(ra(start_var), op("RSUB", "QA", 15), w(IDXB))
    I(ra(start_var), op("ADD", "QA", LA))
    I(ra(start_var), op("PASSX", "QA"), *((w(IDX),) if count else ()))
    I(setx(2))                         # X2 = LA + start
    I(ra(LN), rb(start_var), op("SUB", "QA", "QB", fl=True))
    I()
    I(jc("Z", skip))
    I(lcr())                           # LC = LN - start
    L(lb)
    I(*ld(0, 2))
    I()
    I(setx(1))
    body()
    if count:
        I(ra(IDX), op("ADD", "QA", 1), w(IDX), addx(2, 1))
        I(ra(IDXB), op("SUB", "QA", 1), w(IDXB), djnz(lb))
    else:
        I(addx(2, 1), djnz(lb))


# ---- screen coordinates, Z, final colour and bounds of the new vertices
# (clipstart..LN-1); bounds only for the reused ones
if FU:
    # gpu3d_gxfu phase 0: every list entry's bounds; the new ones' W, FX, FY, FZ, W1..W3 into their groups; the key
    # into T. Then the zero-dot rule (VPDONE) as before
    L("VPORT")
    I(jc("FRUN", "VPORT", bit=0))
if FF and not FU:
    # the reused pair's bounds (list entries 0, 1: IDX 0 and 1), then the loop's IDX/IDXB for CS = 2
    L("VPRU")
    I(li(0), w(IDX))
    I(li(15), w(IDXB))
    setx_from(LA, 1)
    bvx()
    I(li(1), w(IDX))
    I(li(14), w(IDXB))
    setx_from(LA + 1, 1)
    bvx()
    I(li(2), w(IDX))
    I(li(13), w(IDXB))
    I(li(LA + 2), jmp("VPRUB"))         # R = LA + CS for VPRUB's setx
if not FU:
    L("VPORT")
if FF and not FU:
    # FF: the bounds' start values, the list's IDX/IDXB from CS, vp_ff's prologue and the W-buffer choice in one
    # pass (a jc on R's bit or the flags reads them two instructions after they are made); the reused pair's
    # bounds (CS = 2) in VPRU
    I(li(192 << 4), w(KT))
    I(li(15), w(KB))
    I(li(0), w(WOR))
    I(w(DEG))
    I(ra(CS), op("PASSX", "QA"), w(IDX))
    I(ra(CS), op("RSUB", "QA", 15), w(IDXB))
    I(ra(CS), op("ADD", "QA", LA), jc("BIT", "VPRU", bit=1))   # R two back: CS
    L("VPRUB")
    I(ra(LN), rb(CS), op("SUB", "QA", "QB", fl=True))
    I(setx(2), *ld(FATTR))             # X2 = LA + CS
    I(lcr(), jc("Z", "VPDONE"))        # LC = LN - CS
    I(*ld(0, 2), jc("BIT", "VPNW", bit=1))   # the first new vertex (X1 in vp_ff); W-buffering (FATTR bit 1)
if VFIN == 1:
    I(jc("VBUSY", "VPORT"))       # the last polygon's bounds are written
if not FF:
    I(li(192 << 4), w(KT))
    I(li(15), w(KB))
    I(li(0), w(WOR))
    I(w(DEG))
    I(w(IDX))
    I(*ld(CS))
    I(li(15), w(IDXB))
    I(jnc("BIT", "VPNEW", bit=1))
    setx_from(LA, 1)
    bvx()
    I(li(1), w(IDX))
    I(li(14), w(IDXB))
    setx_from(LA + 1, 1)
    bvx()
if not FF:
    L("VPNEW")
    list_loop(CS, lambda: I(call("VPV")), "VPDONE")
    I(jmp("VPDONE"))


# FinalColor = Color >> 12, then (c << 4) + 0xF unless 0; the record's 9 bits
def fcol(c, dst):
    I(ra(G_C + c, 1), op("SAR", "QA", 12, fl=True))
    I(op("SHL", "R", 4))
    s_ = u("fc")
    I(jc("Z", s_))
    I(op("OR", "R", 15))
    L(s_)
    I(op("AND", "R", 0x1FF), w(dst))


FC = T2 + 4                            # 3 words
VPT = T2 + 7                           # posX, posY, den
PK = T2 + 10                           # packing temporaries (4)


def pack_words():
    """beat words with the colour and texture coordinates:
    W1 = r << 25, W2 = r >> 7 | g << 2 | b << 11 | s << 20,
    W3 = (s & 0xFFFF | t << 16) >> 12"""
    I(ra(FC), op("SHL", "QA", 25), w(G_W1, 1))
    I(ra(FC + 1), op("SHL", "QA", 2), w(PK))
    I(ra(FC + 2), op("SHL", "QA", 11), w(PK + 1))
    I(ra(G_T, 1), op("SHL", "QA", 20), w(PK + 2))
    I(ra(G_T, 1), op("AND", "QA", 0xFFFF), w(PK + 3))
    I(ra(FC), op("SHR", "QA", 7))
    I(rb(PK), op("OR", "R", "QB"))
    I(rb(PK + 1), op("OR", "R", "QB"))
    I(rb(PK + 2), op("OR", "R", "QB"), w(G_W2, 1))
    I(ra(G_T + 1, 1), op("SHL", "QA", 16))
    I(rb(PK + 3), op("OR", "R", "QB"))
    I(op("SHR", "R", 12), w(G_W3, 1))


# viewport transform of the vertex in X1 (melonDS: W to 24 bits; the
# divisions through a 32-bit divider, halved when W > 0xFFFF), Z, colour,
# bounds; the colour, packing and bounds work runs during the divisions
VPS, VPZK, VPKB = PK, PK + 1, PK + 2  # FF viewport: W > 0xFFFF (the halving shift), the Z factor, KB's low bits


def vp_ff(wbuf):
    """FF: the viewport loop over the new vertices CS..LN-1 (list_loop's X2, IDX, IDXB, LC), VPV's results
    bit for bit with the bounds inline (VFIN-lite's BVX), scheduled around the divider: X, Y, then Z
    (not when W-buffering), each started as the last one ends, everything else in their waits; the
    next vertex is loaded during Z's (X3 keeps this one for its G_FZ write). The colour and texture
    coordinate words are read on idle ports after the G_W write (gpu3d_gxvfin)."""
    I()                                # VPORT's prologue (X2, LC, IDX, IDXB) loaded R with the first vertex
    I(setx(1))
    top, w0, vz = u("vpf"), u("vpw0"), u("vpz")
    # nh: the checker takes X-relative words as ranges; these three read words of their own vertex that
    # the loop's writes (G_FX, G_FY, the last vertex's G_FZ through X3) never are
    scope(top)
    L(top)
    I(jc("VARM", top))                 # the last vertex's words are written; arms the unit for G_W
    I(ra(G_P + 3, 1), op("AND", "QA", 0xFFFFFF, fl=True), w(G_W, 1), movx(3, 1), nh())
    I(ra(G_T, 1), rb(G_C, 1), op("SHR", "R", 16))
    I(ra(G_C + 1, 1), rb(G_C + 2, 1), op("MIN", "R", 1), w(VPS), jc("Z", w0))     # W > 0xFFFF: halved
    I(ra(G_W, 1), rb(G_P + 0, 1), op("ADD", "QA", "QB"), w(VPT))                  # posX = x + w
    I(ra(G_W, 1), rb(G_P + 1, 1), op("SUB", "QA", "QB"), w(VPT + 1))              # posY = w - y
    I(ra(G_W, 1), rb(VPS), op("SHR", "QA", "QB"))
    I(ra(G_T + 1, 1), op("SHL", "R", 1), w(VPT + 2))                              # den = (w >> s) << 1
    I(ra(VPT), rb(VPS), op("SHR", "QA", "QB"))
    I(rb(VP4), mac("LD", "R", "QB"))                                              # posX * Viewport[4]
    I(ra(VPT + 1), rb(VPS), op("SHR", "QA", "QB"), w(VPT + 1))
    if not wbuf:
        I(ra(G_P + 2, 1), op("SAR", "QA", 31), w(ZM))                             # z < 0
    I(rb(VPT + 2), op("PASSX", "R", "QB"), divs("D32", 10))                       # X
    if not wbuf:
        I(ra(VPT + 1), rb(VP5), mac("LD", "QA", "QB"), op("SHL", "R", 15))        # posY * Viewport[5]
        I(op("OR", "R", 0x4000), w(VPZK))                                        # +-0x4000: |z| * 0x4000
    else:
        I(ra(VPT + 1), rb(VP5), mac("LD", "QA", "QB"))
    I(ra(G_W, 1), rb(WOR), op("OR", "QA", "QB"), w(WOR))
    I(ra(G_W, 1), op("SLT", "QA", 1))
    I(rb(DEG), op("OR", "R", "QB"), w(DEG))
    waitd()
    I(rb(VPT + 2), op("PASSX", "Q", "QB"), divs("D32", 10))                       # Y; R = X's quotient
    I(rb(VP0), op("ADD", "R", "QB"))
    I(op("AND", "R", 0x1FF), w(G_FX, 1))
    if not wbuf:
        I(ra(G_P + 2, 1), rb(VPZK), mac("LD", "QA", "QB"), op("SHL", "R", 4), nh())
    else:
        I(op("SHL", "R", 4))
    I(rb(IDXB), op("OR", "R", "QB"), w(VPKB))                                    # x << 4 | 15 - i
    waitd()
    if not wbuf:
        I(rb(G_W, 1), op("PASSX", "Q", "QB"), divs("D64", 16), nh())              # Z; R = Y's quotient
        I(rb(VP3), op("ADD", "R", "QB"))
    else:
        I(rb(VP3), op("ADD", "Q", "QB"))
    I(op("AND", "R", 0xFF), w(G_FY, 1))
    I(op("SHL", "R", 13))
    I(rb(VPKB), op("OR", "R", "QB"))
    I(rb(KB), op("MAX", "R", "QB"), w(KB))                                       # KB = max(y << 13 | x << 4 | 15 - i)
    I(ra(G_FY, 1), op("SHL", "QA", 4))
    I(rb(IDX), op("OR", "R", "QB"))
    I(rb(KT), op("MIN", "R", "QB"), w(KT))                                       # KT = min(y << 4 | i)
    tail = u("vpt")
    L(tail)
    I(ra(IDX), op("ADD", "QA", 1), w(IDX), addx(2, 1))
    I(ra(IDXB), op("SUB", "QA", 1), w(IDXB))
    I(*ld(0, 2))                       # the next vertex (past the last one: a list word, unused)
    I()
    I(setx(1))
    if not wbuf:
        waitd()
        # Z = ((z * 0x4000) / w + 0x3FFF) * 0x200 as s32, clamped
        I(rb(ZM), op("XOR", "Q", "QB"))
        I(rb(ZM), op("SUB", "R", "QB"))
        I(op("ADD", "R", 0x3FFF))
        I(op("SHL", "R", 9))
        I(op("MAX", "R", 0))
        I(op("MIN", "R", 0xFFFFFF), w(G_FZ, 3), djnz(top))
    else:
        I(djnz(top))
    I(jmp("VPDONE"))
    scope(None)
    L(w0)                              # w == 0: position 0, Z 0x7FFE00 (as VPV's VPW0)
    I(li(0), ra(G_T + 1, 1), w(G_FX, 1))
    I(w(G_FY, 1))
    I(li(0x7FFE00), w(G_FZ, 1))
    I(call("BVX"))
    I(jmp(tail) if wbuf else jmp(vz))
    if not wbuf:
        # the Z path's tail without a division in flight
        L(vz)
        I(ra(IDX), op("ADD", "QA", 1), w(IDX), addx(2, 1))
        I(ra(IDXB), op("SUB", "QA", 1), w(IDXB))
        I(*ld(0, 2))
        I()
        I(setx(1), djnz(top))
        I(jmp("VPDONE"))


if FU:
    pass
elif FF:
    xclear()
    xrange(1, GRP, GRP + 512 - 16)
    xrange(2, LA, LA + 11)             # list_loop: the list entry (one past the last at the end)
    xrange(3, GRP, GRP + 512 - 16)
    vp_ff(False)
    L("VPNW")
    vp_ff(True)
elif VFIN:
    # gpu3d_gxvfin does the colour, the beat words and the new vertex's bounds from this traffic: armed by
    # the VARM wait, the G_W write starts it, the colour and texture coordinate words are read on idle ports (both paths),
    # the G_FY write gives the bounds. It takes one vertex at a time.
    L("VPV")
    I(jc("VARM", "VPV"))               # waits for the last vertex, then arms the unit for the G_W write below
    I(ra(G_P + 3, 1), op("AND", "QA", 0xFFFFFF, fl=True), w(G_W, 1))
    I(rb(G_P + 1, 1), ra(G_C, 1), op("SUB", "R", "QB"), w(VPT + 1))         # posY = w - y
    I(ra(G_P + 3, 1), rb(G_C + 1, 1), op("AND", "QA", 0xFFFFFF), jc("Z", "VPW0"))
    I(rb(G_P + 0, 1), ra(G_C + 2, 1), op("ADD", "R", "QB"), w(VPT))         # posX = x + w
    I(ra(G_P + 3, 1), rb(G_T, 1), op("AND", "QA", 0xFFFFFF))
    I(ra(G_T + 1, 1), op("SUB", "R", 0x10000, fl=True))                    # C: w <= 0xFFFF
    I(ra(G_W, 1), op("SHL", "QA", 1), w(VPT + 2))                          # den = w << 1
    I(jc("C", "VPDEN"))
    I(ra(VPT), op("SHR", "QA", 1), w(VPT))
    I(ra(VPT + 1), op("SHR", "QA", 1), w(VPT + 1))
    I(ra(G_W, 1), op("BIC", "QA", 1), w(VPT + 2))                          # (w >> 1) << 1
    L("VPDEN")
    I(ra(VPT), rb(VP4), mac("LD", "QA", "QB"))                            # posX * Viewport[4], mod 2^32
    I(ra(G_P + 2, 1), op("SAR", "QA", 31), w(ZM))                         # z < 0
    I(rb(VPT + 2), op("OR", "ZERO", "QB"), divs("D32", 10))
    I(ra(VPT + 1), rb(VP5), mac("LD", "QA", "QB"))                        # posY * Viewport[5]
    waitd()
    I(rb(VP0), op("ADD", "Q", "QB"))
    I(op("AND", "R", 0x1FF), w(G_FX, 1))
    I(rb(VPT + 2), op("OR", "ZERO", "QB"), divs("D32", 10))
    waitd()
    I(rb(VP3), op("ADD", "Q", "QB"))
    I(op("AND", "R", 0xFF), w(G_FY, 1))
    I(*ld(FATTR))
    I()
    I(jc("BIT", "VPBND", bit=1))
    I(*ld(ZM))
    I()
    I(jc("BIT", "VPZN", bit=0))
    I(ra(G_P + 2, 1), mac("LD", "QA", 0x4000), jmp("VPZD"))
    L("VPZN")
    I(ra(G_P + 2, 1), mac("LD", "QA", -0x4000))
    L("VPZD")
    I(rb(G_W, 1), op("OR", "ZERO", "QB"), divs("D64", 16))
    if VFIN == 2:
        bvx()                          # VFIN-lite: the bounds stay in microcode
    waitd()
    I(rb(ZM), op("XOR", "Q", "QB"))
    I(rb(ZM), op("SUB", "R", "QB"))
    I(op("ADD", "R", 0x3FFF))
    I(op("SHL", "R", 9))
    I(op("MAX", "R", 0))
    I(op("MIN", "R", 0xFFFFFF), w(G_FZ, 1), ret())
    L("VPBND")
    I(jmp("BVX") if VFIN == 2 else ret())
    L("VPW0")                          # w == 0: position 0, Z 0x7FFE00
    I(li(0), ra(G_C + 2, 1), rb(G_T, 1), w(G_FX, 1))
    I(ra(G_T + 1, 1), w(G_FY, 1))
    if VFIN == 2:
        I(li(0x7FFE00), w(G_FZ, 1))
        I(jmp("BVX"))
    else:
        I(li(0x7FFE00), w(G_FZ, 1), ret())
else:
    L("VPV")
    I(ra(G_P + 3, 1), op("AND", "QA", 0xFFFFFF, fl=True), w(G_W, 1))
    I(rb(G_P + 1, 1), op("SUB", "R", "QB"), w(VPT + 1))           # posY = w - y
    I(ra(G_P + 3, 1), op("AND", "QA", 0xFFFFFF), jc("Z", "VPW0"))
    I(rb(G_P + 0, 1), op("ADD", "R", "QB"), w(VPT))               # posX = x + w
    I(ra(G_P + 3, 1), op("AND", "QA", 0xFFFFFF))
    I(op("SUB", "R", 0x10000, fl=True))                           # C: w <= 0xFFFF
    I(ra(G_W, 1), op("SHL", "QA", 1), w(VPT + 2))                  # den = w << 1
    I(jc("C", "VPDEN"))
    I(ra(VPT), op("SHR", "QA", 1), w(VPT))
    I(ra(VPT + 1), op("SHR", "QA", 1), w(VPT + 1))
    I(ra(G_W, 1), op("BIC", "QA", 1), w(VPT + 2))                  # (w >> 1) << 1
    L("VPDEN")
    I(ra(VPT), rb(VP4), mac("LD", "QA", "QB"))                    # posX * Viewport[4], mod 2^32
    I(ra(G_P + 2, 1), op("SAR", "QA", 31), w(ZM))                 # z < 0
    I(rb(VPT + 2), op("OR", "ZERO", "QB"), divs("D32", 10))
    I(ra(VPT + 1), rb(VP5), mac("LD", "QA", "QB"))                # posY * Viewport[5]
    I(call("COL01"))
    waitd()
    I(rb(VP0), op("ADD", "Q", "QB"))
    I(op("AND", "R", 0x1FF), w(G_FX, 1))
    I(rb(VPT + 2), op("OR", "ZERO", "QB"), divs("D32", 10))
    I(call("COL2PK"))
    waitd()
    I(rb(VP3), op("ADD", "Q", "QB"))
    I(op("AND", "R", 0xFF), w(G_FY, 1))
    # Z = ((z * 0x4000) / w + 0x3FFF) * 0x200 as s32, clamped (W-buffering: later)
    I(*ld(FATTR))
    I()
    I(jc("BIT", "VPBND", bit=1))
    I(*ld(ZM))
    I()
    I(jc("BIT", "VPZN", bit=0))
    I(ra(G_P + 2, 1), mac("LD", "QA", 0x4000), jmp("VPZD"))
    L("VPZN")
    I(ra(G_P + 2, 1), mac("LD", "QA", -0x4000))
    L("VPZD")
    I(rb(G_W, 1), op("OR", "ZERO", "QB"), divs("D64", 16))
    bvx()
    waitd()
    I(rb(ZM), op("XOR", "Q", "QB"))
    I(rb(ZM), op("SUB", "R", "QB"))
    I(op("ADD", "R", 0x3FFF))
    I(op("SHL", "R", 9))
    I(op("MAX", "R", 0))
    I(op("MIN", "R", 0xFFFFFF), w(G_FZ, 1), ret())
    L("VPBND")
    I(jmp("BVX"))
    L("VPW0")                              # w == 0: position 0, Z 0x7FFE00
    I(li(0), w(G_FX, 1))
    I(w(G_FY, 1))
    I(li(0x7FFE00), w(G_FZ, 1))
    I(call("COL01"))
    I(call("COL2PK"))
    I(jmp("BVX"))

# the final colour and the pre-packed beat words, in two parts (FF: gpu3d_gxvfin's)
if not FF:
    L("COL01")
    fcol(0, FC)
    fcol(1, FC + 1)
    I(ret())
    L("COL2PK")
    fcol(2, FC + 2)
    pack_words()
    I(ret())

# ---- zero-dot rule: rejected when every vertex has the first one's screen
# position and a W beyond DISP_1DOT_DEPTH (only when the outcome waited)
L("VPDONE")
I(*ld(ZWAIT))
I()
I(jnc("BIT", "BOUNDS", bit=0))
if FBS:
    I(*ld(T, fl=True))                 # the unit's key: bit 31 every vertex at the first one's position and beyond the limit
    I()
    I(jc("N", "PREJ"))
    I(jmp("ZDACC"))
setx_from(LA, 1)
I(*ld(G_FX, 1), w(ZX))
I(*ld(G_FY, 1), w(ZY))
I(li(0), w(LI))
L("ZDL")
I(ra(LI), rb(LN), op("SUB", "QA", "QB", fl=True))
I()
I(jnc("LT", "PREJ"))                   # zero dot and all behind
I(ra(LI), op("ADD", "QA", LA))
I()
I(setx(2))
setx_from(0, 1, 2)
I(ra(G_FX, 1), rb(ZX), op("SUB", "QA", "QB", fl=True))
I()
I(jnc("Z", "ZDACC"))
I(ra(G_FY, 1), rb(ZY), op("SUB", "QA", "QB", fl=True))
I()
I(jnc("Z", "ZDACC"))
I(rb(G_W, 1), op("SLT", "ZDOT", "QB"))                        # limit < w
I()
I(jnc("BIT", "ZDACC", bit=0))
I(ra(LI), op("ADD", "QA", 1), w(LI), jmp("ZDL"))
L("ZDACC")
I(call("OCACC"))

# ---- W size (a multiple of 4 covering every W), YBottom > 192 degenerate
L("BOUNDS")
if FU:
    # the unit's key (T): the sort-table operations as WSD's; then phase 1, the header and vertex beats
    I(*ld(T), sm("RB"))
    if EFIN:                           # phase 1 starts here: it reads the ports from two clocks on (no word below does)
        L("BOUNDS1")
        I(jc("FRUN", "BOUNDS2", bit=1))
        L("BOUNDS2")
    else:
        I()
    I(op("ADD", "SCT", 1), sm("WCT"))
    I(op("PASSX", "R"), sm("COMMIT"))
    L("FRB")
    I(jc("FRUN", "FRB", bit=1))
elif VFIN:
    I(jc("VBUSY", "BOUNDS"))      # the bounds and beat words are in the register file
# K4: the smallest multiple of 4 with WOR >> k == 0 (WOR < 2^24, so k <= 24); it also sets kreg,
# which only CULLBIG's FSH reads, after its own K4
if not FU:
    I(ra(WOR), op("K4", "QA"), w(WS))
HV = T2 + 14                           # 2 words
if FU:
    pass
elif FF and USORT:
    # FF: as below, one R chain for word 3's fields, the header's MACs on free ports; T+1 = ybot << 3 |
    # facing << 11 | wbuffer << 12 | degenerate << 13 = ((deg << 2 | wb << 1 | facing) << 8 | ybot) << 3
    L("WSD")
    I(op("RSUB", "R", 16))
    I(op("MAX", "R", 0), w(WSL))       # left shift 16 - wsize
    I(ra(WS), op("SUB", "QA", 16))
    I(op("MAX", "R", 0), w(WSR))       # right shift wsize - 16
    I(ra(KB), op("SHR", "QA", 13), w(HV))                  # YBottom
    I(op("SLT", "R", 193))
    I(op("XOR", "R", 1))
    I(rb(DEG), op("OR", "R", "QB"), w(DEG))
    I(op("SHL", "R", 2))
    I(rb(FATTR), op("OR", "R", "QB"))
    I(op("BIC", "R", 1))               # FATTR bit 1: W-buffering
    I(rb(FACING), op("OR", "R", "QB"))
    I(op("SHL", "R", 8))
    I(rb(HV), op("OR", "R", "QB"))
    I(op("SHL", "R", 3), w(T + 1))
    I(ra(KT), op("SHR", "QA", 4), w(HV + 1))               # YTop
    I(ra(TRT), rb(TRA), op("OR", "QA", "QB"))
    I(op("SHL", "R", 8))
    I(rb(HV), op("OR", "R", "QB"), ra(TEXPAL), mac("LD", "QA", 1))
    I(op("SHL", "R", 8))
    # the key reads its buckets; count it in {t, ybot}; NumPolygons to the front of {t, ytop}
    I(rb(HV + 1), op("OR", "R", "QB"), w(T), sm("RB"), ra(LN), mac("ADD", "QA", 1 << 13))
    I(ra(KT), op("AND", "QA", 15), w(T + 2))               # VTop
    I(op("ADD", "SCT", 1), sm("WCT"))
    I(ra(KB), op("AND", "QA", 15), sm("COMMIT"))
    I(op("RSUB", "R", 15), w(T + 3))                       # VBottom
    scope("hdrf")
    I(ra(HV + 1), mac("ADD", "QA", 1 << 25))
    I(ra(T + 1), mac("ADD", "QA", 1 << 30))
    I(ra(T + 2), mac("ADD", "QA", 1 << 17))
    I(ra(T + 3), mac("ADD", "QA", 1 << 21))
    waito()
    I(*ld(CATTR), out("O0"))
    I(*ld(TEXP), out("O1"))
    I(op("PASSX", "ACCX"), out("O2"))
    I(op("PASSX", "ACCX", sh=32), out("O3"))
    I(out("PUSHH"), *ld(FATTR))
    scope(None)
else:
    L("WSD")
    I(op("RSUB", "R", 16))
    I(op("MAX", "R", 0), w(WSL))           # left shift 16 - wsize
    I(ra(WS), op("SUB", "QA", 16))
    I(op("MAX", "R", 0), w(WSR))           # right shift wsize - 16
    I(ra(KB), op("SHR", "QA", 13))
    I(op("SLT", "R", 193))
    I(op("XOR", "R", 1))
    I(rb(DEG), op("OR", "R", "QB"), w(DEG))

    # ---- sort key, header beat
    I(ra(KB), op("SHR", "QA", 13), w(HV))                  # YBottom
    I(ra(KT), op("SHR", "QA", 4), w(HV + 1))               # YTop
    I(ra(TRT), rb(TRA), op("OR", "QA", "QB"))
    I(op("SHL", "R", 16), w(T))
    I(ra(HV), op("SHL", "QA", 8))
    I(rb(HV + 1), op("OR", "R", "QB"))
    if not USORT:
        I(rb(T), op("OR", "R", "QB"), w(T))
        L("KEYW")
        I(jc("SORTBUSY", "KEYW"))
        I(*ld(T), out("KEY"))
    # word 2: texpal | n << 13 | vtop << 17 | vbot << 21 | ytop << 25;
    # word 3: ytop >> 7 | ybot << 1 | facing << 9 | wbuffer << 10 | degenerate << 11
    if not USORT:
        I(ra(HV), op("SHL", "QA", 3), w(T + 1))
        I(ra(FACING), op("SHL", "QA", 11))
    else:
        # USORT: the key reads its buckets; count it in {t, ybot}; NumPolygons to the front of {t, ytop}
        I(rb(T), op("OR", "R", "QB"), w(T), sm("RB"))
        I(ra(HV), op("SHL", "QA", 3), w(T + 1))
        I(op("ADD", "SCT", 1), sm("WCT"))
        I(ra(FACING), op("SHL", "QA", 11), sm("COMMIT"))
    I(rb(T + 1), op("OR", "R", "QB"), w(T + 1))
    I(ra(FATTR), op("AND", "QA", 2))
    I(op("SHL", "R", 11))
    I(rb(T + 1), op("OR", "R", "QB"), w(T + 1))
    I(ra(DEG), op("SHL", "QA", 13))
    I(rb(T + 1), op("OR", "R", "QB"), w(T + 1))
    I(ra(KT), op("AND", "QA", 15), w(T + 2))               # VTop
    I(ra(KB), op("AND", "QA", 15))
    I(op("RSUB", "R", 15), w(T + 3))                       # VBottom
    scope("hdr")
    I(ra(TEXPAL), mac("LD", "QA", 1))
    I(ra(LN), mac("ADD", "QA", 1 << 13))
    I(ra(T + 2), mac("ADD", "QA", 1 << 17))
    I(ra(T + 3), mac("ADD", "QA", 1 << 21))
    I(ra(HV + 1), mac("ADD", "QA", 1 << 25))
    I(ra(T + 1), mac("ADD", "QA", 1 << 30))
    waito()
    I(*ld(CATTR), out("O0"))
    I(*ld(TEXP), out("O1"))
    I(op("PASSX", "ACCX"), out("O2"))
    I(op("PASSX", "ACCX", sh=32), out("O3"))
    I(out("PUSHH"))
    scope(None)


# ---- vertex beats: FinalW = W normalized to 16 bits; Z, or W-buffering's
# shifted W; word 0 = x | y << 9 | z << 17, word 1 = z >> 15 | w << 9 | W1
Z0 = V()                               # never written: 0


def beat(wbuf):
    if wbuf:
        I(ra(G_W, 1), rb(WSR), op("SHR", "QA", "QB"))
        I(rb(WSR), op("SHL", "R", "QB"), ra(G_FX, 1), mac("LD", "QA", 1))   # z = (W >> s) << s
        I(mac("ADD", "R", 1 << 17))
        I(ra(G_FY, 1), mac("ADD", "QA", 1 << 9))
        I(ra(G_W, 1), rb(WSL), op("SHL", "QA", "QB"))
        I(rb(WSR), op("SHR", "R", "QB"))
        I(op("SHL", "R", 11))
        I(mac("ADD", "R", 1 << 30))
    else:
        I(ra(G_W, 1), rb(WSL), op("SHL", "QA", "QB"))
        I(rb(WSR), op("SHR", "R", "QB"), ra(G_FX, 1), mac("LD", "QA", 1))
        I(op("SHL", "R", 11))
        I(mac("ADD", "R", 1 << 30))
        I(ra(G_FY, 1), mac("ADD", "QA", 1 << 9))
        I(ra(G_FZ, 1), mac("ADD", "QA", 1 << 17))
    waito()
    I(op("PASSX", "ACCX"), out("O0"))
    I(rb(G_W1, 1), op("OR", "ACCX", "QB", sh=32), out("O1"))
    I(*ld(G_W2, 1), out("O2"))
    I(*ld(G_W3, 1), out("O3"))
    I(out("PUSHV"))


def beats_ff(wbuf):
    """FF: the vertex beats of list entries 0..LN-1 (LN >= 3), each loading the next entry's group into X3
    while it works (X1 takes it with the push)"""
    lb = u("bt")
    I(rb(LN), op("OR", "ZERO", "QB"), setxi(2, LA))
    I(*ld(LA))
    I(lcr())                           # LC = LN
    I(setx(1))                         # X1 = list entry 0
    L(lb)
    if wbuf:
        I(ra(G_W, 1), rb(WSR), op("SHR", "QA", "QB"))
        I(rb(WSR), op("SHL", "R", "QB"), ra(G_FX, 1), mac("LD", "QA", 1))  # z = (W >> s) << s
        I(mac("ADD", "R", 1 << 17), ra(G_W, 1), rb(WSL), op("SHL", "QA", "QB"))
        I(rb(WSR), op("SHR", "R", "QB"), ra(G_FY, 1), mac("ADD", "QA", 1 << 9))
        I(op("SHL", "R", 11))
        I(mac("ADD", "R", 1 << 30), ra(1, 2), op("PASSX", "QA"))
        I()
    else:
        # word 1 = z >> 15 | FinalW << 9 | W1: FinalW << 9 | W1 by the ALU (BW1), the MACs only x, y << 9,
        # z << 17 (no carries between them); the output wait three after the last beat's push
        BW1 = PK + 3
        I(ra(G_W, 1), rb(WSL), op("SHL", "QA", "QB"))
        I(rb(WSR), op("SHR", "R", "QB"), ra(G_FX, 1), mac("LD", "QA", 1))
        I(op("SHL", "R", 9))
        waito()
        I(rb(G_W1, 1), op("OR", "R", "QB"), w(BW1), ra(G_FY, 1), mac("ADD", "QA", 1 << 9))
        I(rb(G_W2, 1), op("OR", "ZERO", "QB"), out("O2"), ra(G_FZ, 1), mac("ADD", "QA", 1 << 17))
        I(ra(1, 2), op("PASSX", "QA"))                                    # the next entry's group
        I(rb(G_W3, 1), op("OR", "ZERO", "QB"), out("O3"))
        I(op("PASSX", "ACCX"), out("O0"), setx(3))
        I(rb(BW1), op("OR", "ACCX", "QB", sh=32), out("O1"), addx(2, 1))
        I(out("PUSHV"), movx(1, 3), djnz(lb))
        I(jmp("COMMIT"))
        return
    I(setx(3))
    waito()
    I(op("PASSX", "ACCX"), out("O0"), addx(2, 1))
    I(rb(G_W1, 1), op("OR", "ACCX", "QB", sh=32), out("O1"))
    I(*ld(G_W2, 1), out("O2"))
    I(*ld(G_W3, 1), out("O3"))
    I(out("PUSHV"), movx(1, 3), djnz(lb))
    I(jmp("COMMIT"))


if FU:
    pass
elif not (FF and USORT):
    I(*ld(FATTR))
if not FU:
    I()
    I(jc("BIT", "OVWBL", bit=1))
if FU:
    pass
elif FF:
    xclear()
    xrange(1, GRP, GRP + 512 - 16)
    xrange(2, LA, LA + 11)
    xrange(3, GRP, GRP + 512 - 16)
    beats_ff(False)
    L("OVWBL")
    beats_ff(True)
else:
    list_loop(Z0, lambda: beat(False), "COMMIT", count=not FF)
    I(jmp("COMMIT"))
    L("OVWBL")
    list_loop(Z0, lambda: beat(True), "COMMIT", count=not FF)

# ---- commit: NumPolygons, NumVertices (+2 copies of reused vertices when the
# polygon has a different vertex count than the last one); the next strip
# polygon's reusable vertices
xclear()
xrange(1, GRP, GRP + 512 - 16)
xrange(2, GRP, GRP + 512 - 16)
L("COMMIT")
if CM:
    # the polygon unit commits it (NP, NV and the NPNV word, LSREUSE and the reused pair, as below), at stage O
    I(cmt(), ret())
else:
    # DS (DSR): a clipped polygon (the clip took new vertices) shares no vertices: CLPV = 1
    I(li(0), w(CLPV))
    I(jnc("DSR", "CMV0", bit=0))
    I(ra(POOL), op("SUB", "QA", grp(NSLOTGRP)))
    I(op("SLT", "ZERO", "R"), w(CLPV))
    L("CMV0")
    I(ra(NP), op("ADD", "QA", 1), w(NP))
    I(ra(LN), rb(CS), op("SUB", "QA", "QB"), w(T))
    I(ra(LN), rb(VLIM), op("XOR", "QA", "QB"))
    I(op("SLT", "ZERO", "R"))              # LN != VLIM (R >= 0)
    I(rb(CLPV), op("OR", "R", "QB"))       # or, on the DS, clipped
    I(op("RSUB", "R", 0))
    I(rb(CS), op("AND", "R", "QB"))        # CS == 2 and LN != VLIM: 2
    I(rb(T), op("ADD", "R", "QB"))
    I(rb(NV), op("ADD", "R", "QB"), w(NV))
    I(op("SHL", "R", 16))
    I(rb(NP), op("OR", "R", "QB"), out("NPNV"))
    I(li(0), w(LSREUSE))
    I(*ld(PMODE))
    I()
    I(jnc("BIT", "CMEND", bit=1))
    # DS (DSR, gpu3d_gxeng DS_STRIPCLIP; hwref runs 15-19): a polygon that was clipped at all is stored as a
    # separate polygon, so the next strip polygon shares nothing with it (melonDS shares when the clip left
    # lastpolyverts vertices and both shared ones are original)
    I(ra(CLPV), op("OR", "QA", 0, fl=True))
    I()
    I(jnc("Z", "CMEND"))
    # reusable: n == lastpolyverts and both vertices unclipped (slot groups)
    I(ra(LN), rb(VLIM), op("SUB", "QA", "QB", fl=True))
    I()
    I(jnc("Z", "CMEND"))
    I(*ld(PMODE))
    I()
    I(jc("BIT", "CMQ", bit=0))
    I(*((pu(PU_NCONS),) if PU else ld(NCONS)))   # PU: NumConsecutivePolygons' parity in the polygon unit
    I()
    I(jnc("BIT", "CME", bit=0))
    I(*ld(LA + 2), w(T))                   # (2, 1)
    I(*ld(LA + 1), w(T + 1), jmp("CMC"))
    L("CME")
    I(*ld(LA), w(T))                       # (0, 2)
    I(*ld(LA + 2), w(T + 1), jmp("CMC"))
    L("CMQ")
    I(*ld(LA + 3), w(T))                   # (3, 2)
    I(*ld(LA + 2), w(T + 1))
    L("CMC")
    I(ra(T), op("SLT", "QA", grp(NSLOTGRP)), w(T + 2))
    I(ra(T + 1), op("SLT", "QA", grp(NSLOTGRP)))
    I(rb(T + 2), op("AND", "R", "QB"))
    I()
    I(jnc("BIT", "CMEND", bit=0))
    if PAR >= 1:
        # VREF (step 1): the next polygon's reused pair are references to the slot groups that hold them (no 16-word
        # copies): the slot groups keep the two newest strip vertices until the next polygon (a strip's next vertex
        # takes the oldest's slot). Nothing but the clip reads a reused vertex's Position[3] (the bounds, beats and
        # zero-dot rule read G_W, already W masked to 24 bits) or writes the vertex (the clip's colour masks), so a
        # reused polygon that is clipped takes COPYV's copies first (NOTRIV)
        I(*ld(T), w(SLOT + 4))
        I(*ld(T + 1), w(SLOT + 5))
    elif FF:
        I(*ld(T))
        I(*ld(SLOT + 4))
        I(setx(1))                         # R two back: T
        I(setx(2), call("COPYV"))          # R two back: SLOT[4]
        I(*ld(T + 1))
        I(*ld(SLOT + 5))
        I(setx(1))
        I(setx(2), call("COPYV"))
    else:
        setx_from(T, 1)
        setx_from(SLOT + 4, 2)
        I(call("COPYV"))
        setx_from(T + 1, 1)
        setx_from(SLOT + 5, 2)
        I(call("COPYV"))
    I(li(1), w(LSREUSE))
    L("CMEND")
    I(ret())

# a reused vertex: the 16 words, with Position[3] = W24
_mute = CLU
scope("copyv")
L("COPYV")
if FBS:
    for k in (0, 1, 2, 4, 5, 6, 8, 9):
        I(*ld(k, 1), w(k, 2), nh())
    I(ra(G_P + 3, 1), op("AND", "QA", 0xFFFFFF), w(G_P + 3, 2), nh())
else:
  for k in range(16):
    I(*ld(G_W if k == 3 else k, 1), w(k, 2), nh())
I(ret())
scope(None)

# ======================================================================
# clipping (ClipPolygon): the list LA (LN entries) from CS; planes z, y, x,
# each as two halves (+: comp > w out, LA -> LB; -: comp < -w out, LB -> LA);
# with ATT the colours and texture coordinates are interpolated too, and
# the colours masked after each plane. The far plane (z > w without polygon
# attribute bit 12) ends the z plane with no vertices: the next planes then
# start from CS again (melonDS's ClipAgainstPlane returning 0).
# ======================================================================
xclear()
xrange(1, GRP, GRP + 512 - 16)
xrange(2, LA, GRP + 512)
xrange(3, LA, GRP + 512)
COMP, FARF, XB1, XB2 = T2 + 12, T2 + 13, T2 + 14, T2 + 15   # plane component; far plane hit (bit 1: the pool ran out, seg); group bases


def segc(off, sx16):
    """new[off] = in + (out - in) * num / den (64-bit, truncated)"""
    I(ra(off, 2), rb(off, 1), op("SUB", "QA", "QB"), w(DV))
    I(rb(NUM), op("XOR", "R", "QB"), w(TS))                   # product sign
    I()
    ng, dv, ad, st = u("sn"), u("sd"), u("sa"), u("st")
    I(jc("BIT", ng, bit=31))
    I(ra(DV), rb(NUM), mac("LD", "QA", "QB"), jmp(dv))
    L(ng)
    I(ra(DV), rb(NNUM), mac("LD", "QA", "QB"))
    L(dv)
    I(rb(DEN), op("OR", "ZERO", "QB"), divs("D64", 32))
    waitd()
    I(*ld(TS))
    I()
    I(jnc("BIT", ad, bit=31))
    I(rb(off, 1), op("RSUB", "Q", "QB"), jmp(st))           # in - q
    L(ad)
    I(rb(off, 1), op("ADD", "Q", "QB"))                       # in + q
    L(st)
    if sx16:
        I(op("SX16", "R"), w(off, 3))
    else:
        I(w(off, 3))


# ClipSegment's interpolation: X1 in (outside), X2 out (inside), X3 new;
# Position[comp] is interpolated too and then replaced by the caller. The
# words go in order (X1..X3 step by one): Position, then with ATT Color and
# (one word on) TexCoords, which are s16.
def segv_loop(n, sx16, nxt):
    lb = u("sv")
    I(lci(n))
    L(lb)
    segc(0, sx16)
    I(addx(1, 1))
    I(addx(2, 1))
    I(addx(3, 1), djnz(lb))


def segc_prep(off):
    """the accumulator = |(out - in) * num| for word off; TS = its sign (bit 31)"""
    I(ra(off, 2), rb(off, 1), op("SUB", "QA", "QB"), w(DV))
    I(rb(NUM), op("XOR", "R", "QB"), w(TS))                   # product sign
    I()
    ng, dv = u("sn"), u("sd")
    I(jc("BIT", ng, bit=31))
    I(ra(DV), rb(NUM), mac("LD", "QA", "QB"), jmp(dv))
    L(ng)
    I(ra(DV), rb(NNUM), mac("LD", "QA", "QB"))
    L(dv)


xrange(1, GRP, GRP + 512)
xrange(2, GRP, GRP + 512)
xrange(3, GRP, GRP + 512)
CLIPF = PAR >= 2 and not os.environ.get("GX_CLIPF_OLD")
# CLIPH (the package's image, up3mc: the others have no room): HALF one copy a sign, and SEGV for a z plane without
# word 2's division (the caller rewrites Position[comp])
CLIPH = CM and not os.environ.get("GX_CLIPH_OLD")
# RAREOP (up3mc): no MAX, MIN or SX11 in the image, so the engine builds none (gpu3d_gxeng CMX)
RAREOP = CM and CLIPF
# CLIPQ (up3mc): one division a new vertex, G = floor(num * 2^31 / den) + 1, and every word of it (Position, Color,
# TexCoords) as out + trunc0((in - out) * G / 2^31), one word every two clocks. The quotient is exact while
# |in - out| * den < 2^31 and otherwise one too far with a chance of about |in - out| / 2^31 (R400, J26); num == den
# takes the inside vertex's words. The vertex's list entry, its group and the red rule run under the division.
CLIPQ = CLIPH and not os.environ.get("GX_CLIPQ_OLD")
# CLIPS (up3mc, geo9): the same list walk and plane order with less bookkeeping: the loop counter ends the walk, a
# vertex's list entry is prepared under its test, PPREV is the index after the last outside vertex (nothing to write for
# an inside one), the reused pair is only copied where there is one, and a plane no vertex is outside of costs 3 clocks
CLIPS = CLIPQ and not os.environ.get("GX_CLIPS_OLD")
if CLIPF:
    CF16 = ZM                                                    # F16 << 15 (TS and DV are segc_prep's; ZM is the
                                                                 # viewport's, written per vertex after the clip)
    # CLIPF (plan-next §21 option C, the maintainer 2026-11-27; R400 a known difference): Position by exact division per word
    # (as below: DS-exact geometry and vertex counts); Color and TexCoords by one factor a new vertex,
    # F16 = round(NUM' * 2^16 / DEN) << 15 with NUM' = NUM clamped to [0, DEN] (R400's best model: rounded, 16 bits,
    # from the outside vertex; 0xFFFF at most), each word as out + trunc0((in - out) * F16 / 2^31) through ACCX's
    # xsh-7 view (acc[62:31], toward zero by the adder's carry). X1 out, X2 in, X3 new.
    def clipf_words(ks, fw):
        """a word: a_k = in - out; b_k = F * R; e_k = out + acc[62:31], fused with b_(k+1) three after b_k (the
        accumulator is read three after its MAC, before the next MAC's product lands)"""
        ks = list(ks)
        def e(k):
            return [rb(k, 1), op("ADD", "ACCX", "QB", sh=31), w(k, 3), nh()]
        sc = u("cfw")
        scope(sc)
        for j, k in enumerate(ks):
            I(ra(k, 2), rb(k, 1), op("SUB", "QA", "QB"))
            if j:
                I()
            I(ra(fw), mac("LD", "QA", "R"), *(e(ks[j - 1]) if j else ()))
        I()
        I()
        I(*e(ks[-1]))
        scope(None)
    if CLIPQ:
        G31, NG, XC = CF16, DV, TS                               # the fraction; the new group; the new group + COMP
        L("SEGQ")                                                # the division runs; X1 out, X2 in
        I(ra(POOL), op("SUB", "QA", grp(32), fl=True))           # (the pool's end: segq)
        I(ra(LCNT), rb(DSTB), op("ADD", "QA", "QB"))
        I(jnc("LT", "SGQO"))
        L("SGQB")
        I(setx(3))                                               # the list's next entry: the new group
        I(*ld(POOL), w(0, 3))
        I(ra(POOL), rb(COMP), op("ADD", "QA", "QB"), w(XC))
        I(setx(3))                                               # the new group
        I(*ld(POOL), w(NG))
        I(ra(POOL), op("ADD", "QA", 16), w(POOL))
        I(ra(LCNT), op("ADD", "QA", 1), w(LCNT))
        I(li(1), w(NEWV), jnc("DSR", "SGQR", bit=2))
        # DS (DSR bit argument 2, gpu3d_gxeng DS_CLIPRED; hwref rules3d clip_col, run 21): red is interpolated
        # without the colour fill, from (c << 12) rather than (c << 12) | 0xFFF: both ends' red loses its low
        # 12 bits first (the outside vertex is dropped, and the inside one is masked and refilled with the
        # plane, CMASK)
        for xg in (1, 2):
            I(ra(G_C, xg), op("AND", "QA", -4096), w(G_C, xg))
        L("SGQR")
        waitd()
        I(op("ADD", "Q", 0 if os.environ.get("GX_CLIPQ_MUT") else 1), w(G31))   # (mutant: the fraction truncated)
        I()
        I(jc("BIT", "SGQE", bit=31))                             # num == den: the new vertex is the inside one
        L("SGQW")
        scope("cq")
        ks = (0, 1, 2, 3, 4, 5, 6, 8, 9)
        ins = [[nh()] for _ in range(2 * len(ks) + 4)]
        for j, k in enumerate(ks):
            ins[2 * j] += [ra(k, 2), rb(k, 1), op("SUB", "QA", "QB")]
            ins[2 * j + 1] += [ra(G31), mac("LD", "QA", "R")]
            ins[2 * j + 5] += [rb(k, 1), op("ADD", "ACCX", "QB", sh=31), w(k, 3)]
        ins[18] += [*ld(XC)]                                     # X2 = the new group + COMP (segq reads Position[3] in X3)
        ins[20] += [setx(2), *ld(NG)]                            # and X1 the new group, in segq's first word after the return
        ins[21] += [ret()]
        for parts in ins:
            I(*parts)
        scope(None)
        L("SGQE")
        I(*ld(XB2))
        I()
        I(setx(1), jmp("SGQW"))                                  # in - out = 0
        L("SGQO")
        I(li(grp(31)), w(POOL))
        I(*ld(FARF))
        I(op("OR", "R", 2), w(FARF))
        I(ra(LCNT), rb(DSTB), op("ADD", "QA", "QB"))
        I(jmp("SGQB"))
    else:
        L("SEGV")
        if RAREOP:
            # NUM' = NUM clamped to [0, DEN] without MAX and MIN: the two compares under the product and the half, the clamps
            # out of line (SEGHI, SEG0 below). One compare on the flags, the other on R's sign: two flag writers in a row
            # would leave LT the second's (the assembler waits for the last writer)
            I(ra(NUM), rb(DEN), op("SUB", "QA", "QB", fl=True))
            I(ra(NUM), op("PASSX", "QA"), mac("LD", "QA", 1 << 16))
            I(ra(DEN), op("SHR", "QA", 1), jnc("LT", "SEGHI"))
            I(mac("ADD", "R", 1), jc("BIT", "SEG0", bit=31))         # NUM' << 16 + DEN / 2: rounded
            L("SEGD")
            I(rb(DEN), op("OR", "ZERO", "QB"), divs("D64", 16))      # F16
        else:
            I(ra(NUM), rb(DEN), op("MIN", "QA", "QB"))
            I(op("MAX", "R", 0))                                         # NUM' in [0, DEN] (where the 32-bit DEN wraps)
            I(mac("LD", "R", 1 << 16))
            I(ra(DEN), op("SHR", "QA", 1))
            I(mac("ADD", "R", 1))                                        # NUM' << 16 + DEN / 2: rounded
            I(rb(DEN), op("OR", "ZERO", "QB"), divs("D64", 16))          # F16
        if CLIPH:
            I(*ld(COMP, fl=True))                                    # (under the F16 divide) Z: an x plane
        waitd()
        if RAREOP:
            I(op("SHR", "Q", 16))                                    # 0x10000 (the most, NUM' = DEN) to 0xFFFF
            I(op("SUB", "Q", "R"))
        else:
            I(op("MIN", "Q", 0xFFFF))
        I(op("SHL", "R", 15), w(CF16))                               # F16 << 15
        # Position: exact, software-pipelined as SGVL below, without the plane's own word (the caller rewrites
        # Position[comp]): an x plane words 1, 2, 3, a y plane 0, 2, 3, a z plane 0, 1, 3; the first word the same code
        if CLIPH:
            I(jnc("Z", "CFP"))
            for xg in (1, 2, 3):
                I(addx(xg, 1))
            L("CFP")
        I(lci(2 if CLIPH else 3))
        segc_prep(0)
        I(rb(DEN), op("OR", "ZERO", "QB"), divs("D64", 32))
        I(ra(TS), op("SAR", "QA", 31), w(SGM))

        def cf_step(d):
            """word j + d's subtract and multiply under word j's divide, then word j and the next divide"""
            segc_prep(d)
            waitd()
            I(rb(SGM), op("XOR", "Q", "QB"))
            I(rb(DEN), op("PASSX", "R", "QB"), divs("D64", 32))
            I(rb(SGM), op("SUB", "R", "QB"), addx(2, d))
            I(rb(0, 1), op("ADD", "R", "QB"), w(0, 3))
            I(ra(TS), op("SAR", "QA", 31), w(SGM), addx(1, d))
        if CLIPH:
            I(ra(COMP), op("SUB", "QA", 0 if os.environ.get("GX_CLIPZ_MUT") else 1, fl=True))   # (mutant: y planes as z)
            I()
            I(jc("N", "CFVL"))
            I(jnc("Z", "CFZ"))
            cf_step(2)                                               # y: word 0, then CFVL once from word 2
            I(addx(3, 1))                                            # (twice, not addx(3, 2): a dictionary word fewer)
            I(addx(3, 1))
            I(lci(1), jmp("CFVL"))
            L("CFZ")
            cf_step(1)
            I(addx(3, 1))
            cf_step(2)
            I(addx(3, 2), jmp("CFT"))
        L("CFVL")
        segc_prep(1)
        waitd()
        I(rb(SGM), op("XOR", "Q", "QB"))
        I(rb(DEN), op("PASSX", "R", "QB"), divs("D64", 32))
        I(rb(SGM), op("SUB", "R", "QB"), addx(2, 1))
        I(rb(0, 1), op("ADD", "R", "QB"), w(0, 3))
        I(ra(TS), op("SAR", "QA", 31), w(SGM), addx(1, 1))
        I(addx(3, 1), djnz("CFVL"))
        L("CFT")
        waitd()
        I(rb(SGM), op("XOR", "Q", "QB"), addx(2, 1))
        I(rb(SGM), op("SUB", "R", "QB"))
        I(rb(0, 1), op("ADD", "R", "QB"), w(0, 3), addx(1, 1))
        I(addx(3, 1))
        L("SEGVT")
        I(*ld(ATT))
        I()
        I(jnc("BIT", "SEGVR", bit=0))
        clipf_words((0, 1, 2, 4, 5), CF16)                           # Color, TexCoords (X1..X3 now at word 4)
        L("SEGVR")
        I(ret())
        if RAREOP:
            L("SEGHI")                                               # NUM >= DEN: NUM' = DEN, or 0 where DEN is negative
            I(ra(DEN), op("PASSX", "QA"), mac("LD", "QA", 1 << 16))
            I(ra(DEN), op("SHR", "QA", 1))
            I(mac("ADD", "R", 1), jnc("BIT", "SEGD", bit=31))
            L("SEG0")                                                # NUM' = 0: DEN / 2
            I(ra(DEN), op("SHR", "QA", 1))
            I(mac("LD", "R", 2 if os.environ.get("GX_SEG0_MUT") else 1), jmp("SEGD"))    # (mutant: twice the half)
else:
    L("SEGV")
    # Position, and with ATT Color (7 words in a row), software-pipelined: word j's subtract and multiply run
    # under word j-1's divide (the divider holds its numerator), and word j-1 is finished under word j's.
    # The quotient's sign is applied as (q ^ s) - s with s = TS >> 31 (SGM, the pending word's).
    I(*ld(ATT))
    I(lci(3))
    I(jnc("BIT", "SGV4", bit=0))
    I(lci(6))
    L("SGV4")
    segc_prep(0)
    I(rb(DEN), op("OR", "ZERO", "QB"), divs("D64", 32))
    I(ra(TS), op("SAR", "QA", 31), w(SGM))
    L("SGVL")                              # X at the pending word j-1; word j at offset 1
    segc_prep(1)
    waitd()
    I(rb(SGM), op("XOR", "Q", "QB"))
    I(rb(DEN), op("PASSX", "R", "QB"), divs("D64", 32))          # word j's divide; R kept
    I(rb(SGM), op("SUB", "R", "QB"), addx(2, 1))
    I(rb(0, 1), op("ADD", "R", "QB"), w(0, 3))                   # in + q
    I(ra(TS), op("SAR", "QA", 31), w(SGM), addx(1, 1))
    I(addx(3, 1), djnz("SGVL"))
    waitd()
    I(rb(SGM), op("XOR", "Q", "QB"), addx(2, 1))
    I(rb(SGM), op("SUB", "R", "QB"))
    I(rb(0, 1), op("ADD", "R", "QB"), w(0, 3), addx(1, 1))
    I(*ld(ATT), addx(3, 1))
    I()
    I(jnc("BIT", "SEGVR", bit=0))
    # TexCoords (s16), one word on
    I(addx(1, 1))
    I(addx(2, 1))
    I(addx(3, 1))
    if os.environ.get("GX_CLIPTC_OLD"):
        segv_loop(2, True, None)
    else:
        # CLIPTC: the two words pipelined as SGVL (word 1's subtract and multiply under word 0's divide), each with
        # 16 quotient bits: |out - in| <= 0xFFFF for s16 words and num / den <= 1, so the quotient fits (the divider
        # restarts with 64 bits if it ever does not)
        tq = 16
        segc_prep(0)
        I(rb(DEN), op("OR", "ZERO", "QB"), divs("D64", tq))
        I(ra(TS), op("SAR", "QA", 31), w(SGM))
        segc_prep(1)
        waitd()
        I(rb(SGM), op("XOR", "Q", "QB"))
        I(rb(DEN), op("PASSX", "R", "QB"), divs("D64", tq))       # word 1's divide; R kept
        I(rb(SGM), op("SUB", "R", "QB"), addx(2, 1))
        I(rb(0, 1), op("ADD", "R", "QB"))                         # in + q
        I(op("SX16", "R"), w(0, 3), addx(3, 1))
        I(ra(TS), op("SAR", "QA", 31), w(SGM), addx(1, 1))
        waitd()
        I(rb(SGM), op("XOR", "Q", "QB"), addx(2, 1))
        if not os.environ.get("GX_CLIPTC_MUT"):                 # mutant: word 1's sign correction left out
            I(rb(SGM), op("SUB", "R", "QB"))
        I(rb(0, 1), op("ADD", "R", "QB"), addx(1, 1))
        I(op("SX16", "R"), w(0, 3), addx(3, 1))
    L("SEGVR")
    I(ret())


xrange(1, GRP, GRP + 512 - 16)
xrange(2, LA, GRP + 512)
xrange(3, LA, GRP + 512)
def x3_at(base_var):
    """X3 = RF[base_var] + COMP"""
    I(ra(base_var), rb(COMP), op("ADD", "QA", "QB"))
    I()
    I(setx(3))


def seg(sgn, name):
    """ClipSegment for the half-plane of sign sgn: X1 outside (XB1), X2
    inside (XB2); the new vertex at POOL, POOL += 16"""
    L(name)
    opn = "SUB" if sgn > 0 else "ADD"
    x3_at(XB2)
    I(ra(3, 2), rb(0, 3), op(opn, "QA", "QB"), w(T))       # w' - s comp'
    x3_at(XB1)
    I(ra(3, 1), rb(0, 3), op(opn, "QA", "QB"), w(NUM))     # num = w - s comp
    I()
    I(rb(T), op("SUB", "R", "QB", fl=True), w(DEN))         # den = num - (w' - s comp')
    I()
    pos = u("sg")
    I(jnc("N", pos))
    I(ra(NUM), op("RSUB", "QA", 0), w(NUM))
    I(ra(DEN), op("RSUB", "QA", 0), w(DEN))
    L(pos)
    I(ra(NUM), op("RSUB", "QA", 0), w(NNUM))
    # DS (DSR bit argument 2, gpu3d_gxeng DS_CLIPRED; hwref rules3d clip_col, run 21): red is interpolated
    # without the colour fill, from (c << 12) rather than (c << 12) | 0xFFF: both ends' red loses its low
    # 12 bits first (the outside vertex is dropped, and the inside one is masked and refilled with the
    # plane, CMASK). Not the result less 0xFFF: vertices new in the plane's first half are not refilled yet
    cr = u("cr")
    I(jnc("DSR", cr, bit=2))
    I(*ld(ATT))
    I()
    I(jnc("BIT", cr, bit=0))
    for xg in (1, 2):
        I(ra(G_C, xg), op("AND", "QA", 0xFFF))
        I(ra(G_C, xg), op("SUB", "QA", "R"), w(G_C, xg))
    L(cr)
    # the pool ends with group 31 (above it, 0x400, the position matrix stack): a clip that needs more (a box
    # face with corners far outside, pkw2-city: 17 new vertices from group 16) takes group 31 again and sets
    # FARF bit 1; the caller rejects the polygon, or counts the box face as inside
    pv = u("pv")
    I(ra(POOL), op("SUB", "QA", grp(32), fl=True))
    I()
    I(jc("LT", pv))
    I(li(grp(31)), w(POOL))
    I(*ld(FARF))
    I(op("OR", "R", 2), w(FARF))
    L(pv)
    setx_from(POOL, 3)
    I(ra(POOL), op("ADD", "QA", 16), w(POOL))
    I(call("SEGV"))
    setx_from(XB1, 1)
    # Position[comp] = s * Position[3]
    I(ra(POOL), op("SUB", "QA", 16))
    I()
    I(setx(3))
    I(ra(3, 3), op("RSUB", "QA", 0) if sgn < 0 else op("PASSX", "QA"), w(T))
    I(ra(POOL), op("SUB", "QA", 16))
    I(rb(COMP), op("ADD", "R", "QB"))
    I()
    I(setx(3))
    I(*ld(T), w(0, 3))
    I(li(1), w(NEWV))
    I(ra(POOL), op("SUB", "QA", 16))
    I()
    I(setx(1))
    I(jmp("OCV"))                      # its outcodes for the later planes (OCV returns)


def segq(sgn, name):
    """CLIPQ's ClipSegment: X1 outside, X2 inside, X3 the inside vertex's component word (HALF's test left it there)"""
    L(name)
    opn = "SUB" if sgn > 0 else "ADD"
    I(ra(XB1), rb(COMP), op("ADD", "QA", "QB"))
    I(ra(3, 2), rb(0, 3), op(opn, "QA", "QB"), w(T))       # t = w' - s comp' >= 0
    I(setx(3))
    I(ra(3, 1), rb(0, 3), op(opn, "QA", "QB"))             # num = w - s comp < 0
    if LFU:
        scope("ask")
    I(rb(T), op("RSUB", "R", "QB"), mac("LD", "R", 0x80000000))   # den = t - num; |num| << 31
    if LFU:
        askd()                         # (two clocks: the accumulator's)
        I(op("OR", "ZERO", "R"), divs("D64", 32), call("SEGQ"), nh())
    else:
        I()
        I()
        I(op("OR", "ZERO", "R"), divs("D64", 32), call("SEGQ"))
    # Position[comp] = s * Position[3]
    scope("cq")                        # (Position[3] is SEGQ's fourth word, written long before)
    I(ra(3, 3), op("RSUB", "QA", 0) if sgn < 0 else op("PASSX", "QA"), w(0, 2), setx(1), nh(), ret())
    scope(None)
    # no outcodes (OCV) for the new vertex: it lies between the two it is made from, so it is outside a later plane
    # only if one of them is, whose bit OCM has. (Words rounded one by one can put it one unit outside a plane both
    # ends are inside of; that plane then does not cut it. No census trace and no synthetic one in range differs.)


(segq if CLIPQ else seg)(1, "SEGP")
(segq if CLIPQ else seg)(-1, "SEGN")


def outside(xg):
    """R = 1 when the vertex in X[xg] (its component word in X3) is outside
    the half-plane SG (1: comp > w, 0: comp < -w)"""
    tn, td = u("tn"), u("td")
    I(*ld(SG))
    I()
    I(jnc("BIT", tn, bit=0))
    I(ra(3, xg), rb(0, 3), op("SLT", "QA", "QB"), jmp(td))   # w < comp
    L(tn)
    I(ra(3, xg), op("RSUB", "QA", 0))
    I(ra(0, 3), op("SLT", "QA", "R"))                        # comp < -w
    L(td)


def vertex_x(xg, bvar):
    """X[xg] = list[R] (R: list index + base), its base to bvar; X3 = base + COMP"""
    I()
    I(setx(2))
    I(*ld(0, 2), w(bvar))
    I(rb(COMP), op("ADD", "R", "QB"))
    I(setx(xg))
    I(setx(3))


# ClipAgainstPlane, one half (sign SG): list SRCB (LN entries) -> DSTB, from CS
if not CLIPH:
    L("HALF")
    setx_from(SRCB, 1)
    setx_from(DSTB, 3)
    I(*ld(0, 1), w(0, 3))                  # the first two (kept when clipstart is 2)
    I(*ld(1, 1), w(1, 3))
    I(*ld(CS), w(LI))
    I(w(LCNT))
    L("HT")
    I(ra(LI), rb(LN), op("SUB", "QA", "QB", fl=True))
    I()
    I(jnc("LT", "HE"))
    I(ra(LI), rb(SRCB), op("ADD", "QA", "QB"))
    vertex_x(1, XB1)
    outside(1)
    I()
    I(jc("BIT", "HO", bit=0))
    I(ra(LCNT), rb(DSTB), op("ADD", "QA", "QB"))
    I()
    I(setx(3))
    I(*ld(XB1), w(0, 3))
    I(ra(LCNT), op("ADD", "QA", 1), w(LCNT), jmp("HN"))
    L("HO")
    I(*ld(SG))                             # the far plane: z > w without attribute bit 12
    I(ra(COMP), op("SUB", "QA", 2, fl=True))
    I(jnc("BIT", "HNF", bit=0))
    I(*ld(CATTR))
    I(jnc("Z", "HNF"))
    I(jnc("BIT", "HFAR", bit=12))
    L("HNF")
    for side in (-1, 1):
        sk, ok = u("hs"), u("hk")
        if side < 0:                       # previous: i - 1, or n - 1
            I(ra(LI), op("SUB", "QA", 1, fl=True))
            I()
            I(jnc("N", ok))
            I(ra(LN), op("SUB", "QA", 1))
        else:                              # next: i + 1, or 0
            I(ra(LI), op("ADD", "QA", 1))
            I(rb(LN), op("SUB", "R", "QB", fl=True))
            I(ra(LI), op("ADD", "QA", 1))
            I(jnc("Z", ok))
            I(li(0))
        L(ok)
        I(rb(SRCB), op("ADD", "R", "QB"))
        vertex_x(2, XB2)
        outside(2)
        I()
        I(jc("BIT", sk, bit=0))            # the neighbour is outside too
        I(*ld(SG))
        I()
        sn = u("hsn")
        I(jnc("BIT", sn, bit=0))
        I(call("SEGP"))
        I(jmp(sn + "d"))
        L(sn)
        I(call("SEGN"))
        L(sn + "d")
        I(ra(LCNT), rb(DSTB), op("ADD", "QA", "QB"))
        I()
        I(setx(3))
        I(ra(POOL), op("SUB", "QA", 16), w(0, 3))
        I(ra(LCNT), op("ADD", "QA", 1), w(LCNT))
        setx_from(XB1, 1)                  # X1: the vertex again
        L(sk)
    L("HN")
    I(ra(LI), op("ADD", "QA", 1), w(LI), jmp("HT"))
    L("HE")
    I(*ld(LCNT), w(LN), ret())
else:
    # CLIPH: one copy a sign (HALFP: comp > w outside, HALFN: comp < -w), the outside test and the segment's sign
    # known; and an outside vertex's previous neighbour (i - 1, from the second vertex the loop takes on) is the
    # vertex the loop tested last: its bit (PPREV, 0 after a copied vertex, 1 after an outside one) instead of a
    # second test. The same vertices, tests and segments in the same order as HALF (GX_CLIPH_OLD)
    PPREV = T2 + 1                         # (MH: the cull's, free in the clip)

    def outside_s(xg, sg):
        """R = 1 when the vertex in X[xg] (its component word in X3) is outside the half-plane sg"""
        if sg:
            I(ra(3, xg), rb(0, 3), op("SLT", "QA", "QB"))          # w < comp
        else:
            I(ra(3, xg), op("RSUB", "QA", 0))
            I(ra(0, 3), op("SLT", "QA", "R"))                      # comp < -w

    def half(sg):
        nm = "HALFP" if sg else "HALFN"
        t = lambda k: f"{nm}{k}"
        if CLIPS:
            L(nm)
            I(*ld(CS, fl=True), w(LI))
            I(*ld(CS), w(LCNT))
            I(jc("Z", t("S")))
            setx_from(SRCB, 1)
            setx_from(DSTB, 3)
            I(*ld(0, 1), w(0, 3))          # the reused pair (clipstart 2)
            I(*ld(1, 1), w(1, 3))
            L(t("S"))
            I(ra(LN), rb(CS), op("SUB", "QA", "QB", fl=True))
            I(li(15), w(PPREV))            # (no index: nothing tested yet)
            I(lcr())
            I(jc("Z", t("E")))
            L(t("T"))
            I(ra(LI), rb(SRCB), op("ADD", "QA", "QB"))
            vertex_x(1, XB1)
            outside_s(1, sg)
            I(ra(LCNT), rb(DSTB), op("ADD", "QA", "QB"))
            I(jc("BIT", t("O"), bit=0))
            I(setx(3))
            I(*ld(XB1), w(0, 3))
            I(ra(LCNT), op("ADD", "QA", 1), w(LCNT), jmp(t("N")))
        else:
            L(nm)
            setx_from(SRCB, 1)
            setx_from(DSTB, 3)
            I(*ld(0, 1), w(0, 3))              # the first two (kept when clipstart is 2)
            I(*ld(1, 1), w(1, 3))
            I(*ld(CS), w(LI))
            I(w(LCNT))
            L(t("T"))
            I(ra(LI), rb(LN), op("SUB", "QA", "QB", fl=True))
            I()
            I(jnc("LT", t("E")))
            I(ra(LI), rb(SRCB), op("ADD", "QA", "QB"))
            vertex_x(1, XB1)
            outside_s(1, sg)
            I()
            I(jc("BIT", t("O"), bit=0))
            I(ra(LCNT), rb(DSTB), op("ADD", "QA", "QB"))
            I(li(0), w(PPREV))                 # (setx reads R two back)
            I(setx(3))
            I(*ld(XB1), w(0, 3))
            I(ra(LCNT), op("ADD", "QA", 1), w(LCNT), jmp(t("N")))
        L(t("O"))
        if sg:                             # the far plane: z > w without attribute bit 12
            I(ra(COMP), op("SUB", "QA", 2, fl=True))
            I(*ld(CATTR))
            I(jnc("Z", t("F")))
            I(jnc("BIT", "HFAR", bit=12))
            L(t("F"))
        for side in (-1, 1):
            sk, ok, tst = u("hs"), u("hk"), u("hq")
            if side < 0:                   # previous: i - 1 (tested last, unless i is the first: CS), or n - 1
                I(ra(LI), rb(CS), op("SUB", "QA", "QB", fl=True))
                if CLIPS:
                    I()
                    I(jc("Z", tst))
                    I(ra(LI), rb(PPREV), op("SUB", "QA", "QB", fl=True))
                    I()
                    I(jc("Z", sk))         # the neighbour is outside too
                else:
                    I(*ld(PPREV))
                    I(jc("Z", tst))
                    I()
                    I(jc("BIT", sk, bit=0))    # the neighbour is outside too
                I(ra(LI), op("SUB", "QA", 1))
                I(rb(SRCB), op("ADD", "R", "QB"))
                vertex_x(2, XB2)
                I(jmp(ok))
                L(tst)
                I(ra(LI), op("SUB", "QA", 1, fl=True))
                I()
                I(jnc("N", tst + "p"))
                I(ra(LN), op("SUB", "QA", 1))
                L(tst + "p")
            else:                          # next: i + 1, or 0
                I(ra(LI), op("ADD", "QA", 1))
                I(rb(LN), op("SUB", "R", "QB", fl=True))
                I(ra(LI), op("ADD", "QA", 1))
                I(jnc("Z", tst))
                I(li(0))
                L(tst)
            I(rb(SRCB), op("ADD", "R", "QB"))
            vertex_x(2, XB2)
            outside_s(2, sg)
            I()
            I(jc("BIT", sk, bit=0))        # the neighbour is outside too
            L(ok)
            I(call("SEGP" if sg else "SEGN"))
            if not CLIPQ:
                I(ra(LCNT), rb(DSTB), op("ADD", "QA", "QB"))
                I()
                I(setx(3))
                I(ra(POOL), op("SUB", "QA", 16), w(0, 3))
                I(ra(LCNT), op("ADD", "QA", 1), w(LCNT))
            if not CLIPQ or side < 0:
                setx_from(XB1, 1)          # X1: the vertex again
            L(sk)
        if CLIPS:
            I(ra(LI), op("ADD", "QA", 0 if os.environ.get("GX_CLIPH_MUT") else 1), w(PPREV))   # (mutant: as inside)
            L(t("N"))
            I(ra(LI), op("ADD", "QA", 1), w(LI), djnz(t("T")))
        else:
            I(li(0 if os.environ.get("GX_CLIPH_MUT") else 1), w(PPREV))   # (mutant: an outside vertex's bit as inside)
            L(t("N"))
            I(ra(LI), op("ADD", "QA", 1), w(LI), jmp(t("T")))
        L(t("E"))
        I(*ld(LCNT), w(LN), ret())

    half(1)
    half(0)


L("HFAR")                              # ClipAgainstPlane returns 0
I(li(1), w(FARF), ret())

# planes z, y, x; a half-plane no vertex of the list is outside (OCM) would
# return the list unchanged, so it is skipped; the colour mask only changes
# vertices made in that plane (NEWV). The list ping-pongs between LA and LB.
def halfx(sg):
    I(li(sg), w(SG))
    I(*ld(CUR), w(SRCB))
    I(ra(CUR), op("RSUB", "QA", LA + LB), w(DSTB))     # the other list
    I(w(CUR), call("HALFP" if CLIPH and sg else "HALFN" if CLIPH else "HALF"))


L("CLIP")
I(li(0), w(FARF))
I(li(LA), w(CUR))
for comp in (2, 1, 0):
    sk, sp, sm = u("cms"), u("cps"), u("cns")
    if CLIPS:
        I(ra(OCM), op("AND", "QA", 9 << comp, fl=True))
        I(li(0), w(NEWV))
        I(jc("Z", sk))
        I(*ld(OCM))
        I(li(comp), w(COMP))
    else:
        I(li(0), w(NEWV))
        I(li(comp), w(COMP))
        I(*ld(OCM))
        I()
    I(jnc("BIT", sp, bit=comp))
    halfx(1)
    if comp == 2:
        I(*ld(FARF))
        I()
        I(jc("BIT", "CLFAR", bit=0))
    L(sp)
    I(*ld(OCM))
    I()
    I(jnc("BIT", sm, bit=comp + 3))
    halfx(0)
    L(sm)
    if CLIPS and not os.environ.get("GX_CLIPS_CM"):
        # the colour mask only feeds a later plane's interpolation (the final colour is Color >> 12, and the red rule
        # clears an inside vertex's red again): none after the last plane a vertex is outside of, which ends the clip
        if comp:
            later = sum(9 << c for c in range(comp))
            if os.environ.get("GX_CLIPS_MUT"):
                later = 0                                        # (mutant: the clip ends after its first plane)
            I(ra(OCM), op("AND", "QA", later, fl=True))
            I(ra(ATT), rb(NEWV), op("AND", "QA", "QB"))
            I(jc("Z", "CLDONE"))
            I(jnc("BIT", sk, bit=0))
            I(call("CMASK"))
    else:
        I(ra(ATT), rb(NEWV), op("AND", "QA", "QB"))
        I()
        I(jnc("BIT", sk, bit=0))
        I(call("CMASK"))
    L(sk)
# the result back into LA
L("CLDONE")
I(ra(CUR), op("SUB", "QA", LA, fl=True))
I()
I(jc("Z", "CLRET"))
I(ra(LN), op("SUB", "QA", 0, fl=True))
I()
I(jc("Z", "CLRET"))
xrange(1, LA, LB + 10)
setx_from(CUR, 1)
I(setxi(3, LA))
I(*ld(LN))
I()
I(lcr())
L("CLCP")
I(*ld(0, 1), w(0, 3))
I(addx(1, 1))
I(addx(3, 1), djnz("CLCP"))
L("CLRET")
I(ret())
xrange(1, GRP, GRP + 512 - 16)
# the far plane: the z plane returns no vertices, and every later plane then
# keeps only the first clipstart ones (the reused pair, unchanged): melonDS
# ends with LN = clipstart and the list as it came in
L("CLFAR")
I(li(LA), w(CUR))
I(*ld(CS), w(LN), ret())

# Color &= ~0xFFF; Color += 0xFFF for the list's vertices (list CUR)
L("CMASK")
I(*ld(LN, fl=True))
I()
I(jc("Z", "CMRET"))                    # an empty list (a DJNZ count of 0 would be 64)
setx_from(CUR, 2)
I(*ld(LN))
I()
I(lcr())
if CLIPQ:
    I(*ld(0, 2), addx(2, 1))
    I()
    I(setx(1))
    L("CML")                               # four clocks a vertex: the next one's group is read under this one's words
    scope("cm")                            # (a list's groups are all different)
    I(ra(G_C, 1), op("OR", "QA", 0xFFF), w(G_C, 1), nh())
    I(*ld(0, 2), addx(2, 1), nh())
    I(ra(G_C + 1, 1), op("OR", "QA", 0xFFF), w(G_C + 1, 1), nh())
    I(ra(G_C + 2, 1), op("OR", "QA", 0xFFF), w(G_C + 2, 1), setx(1), djnz("CML"), nh())
    scope(None)
else:
    L("CML")
    I(*ld(0, 2))
    I()
    I(setx(1))
    for c in range(3):
        I(ra(G_C + c, 1), op("OR", "QA", 0xFFF), w(G_C + c, 1))
    I(addx(2, 1), djnz("CML"))
L("CMRET")
I(ret())

_mute = False
xclear()
# ======================================================================
# tests
# ======================================================================
def xform_to(base, xg, src, sx=0):
    """base + X[xg] [0..3] = (src (+X[sx]) [0..2], 1) * clip matrix"""
    ins = [[nh()] for _ in range(19)]
    for c in range(4):
        for k in range(4):
            i = 4 * c + k
            if k < 3:
                ins[i] += [ra(src + k, sx), rb(CLIP + 4 * k + c), mac("LD" if k == 0 else "ADD", "QA", "QB")]
            else:
                ins[i] += [ra(CLIP + 12 + c), mac("ADD", "QA", 0x1000)]
        ins[4 * c + 6] += [op("PASSX", "ACCX", sh=12), w(base + c, xg)]
    return ins


L("POSTEST")
I(ra(PARAM), op("SX16", "QA"), w(CURV))
I(ra(PARAM), op("SAR", "QA", 16), w(CURV + 1))
I(ra(PARAM + 1), op("SX16", "QA"), w(CURV + 2))
I(jnc("DIRTY", "PT1"))
I(call("CLIPUPD"))
if M32:
    I()                                # (its last word returns with the matrix's last write)
L("PT1")
if PAR >= 2:
    # TEST (step 2): the transform on the vector MAC, as a vertex's (four steps of the clip-matrix rows times
    # CurVertex's latch, which the CURV writes above fill; the lanes read 3 after the last step); the results go
    # to POSTEST, which gpu3d_gxeng shadows for gpu3d_geom's reads (no MMIO service)
    I()                                # the last CURV write reaches the latch before the third step reads it
    scope("ptv")
    ins = [[nh()] for _ in range(10)]
    for k in range(4):
        ins[k] += [vmac("VLD" if k == 0 else "VADD", "MB3")]
    for c in range(4):
        ins[6 + c] += [op("PASSX", vxr(c)), w(POSTEST + c)]
    for parts in ins:
        I(*parts)
    scope(None)
    I(out("TDONE"), jmp("D1"))
else:
    scope("pt")
    for parts in xform_to(POSTEST, 0, CURV):
        I(*parts)
    scope(None)
    I(out("TDONE"), jmp("D1"))

# VecTest: (normal * vector matrix) >> 9 as 16 bits, bit 12 extended to 15..12
L("VECTEST")
for k, sh in enumerate((22, 12, 2)):
    I(op("SHL", "P", sh))
    I(op("SAR", "R", 22), w(T + k))
scope("vt")
for c in range(3):
    for k in range(3):
        I(ra(T + k), rb(VEC + 4 * k + c), mac("LD" if k == 0 else "ADD", "QA", "QB"))
    nops(2)
    I(op("PASSX", "ACCX", sh=9), nh(), w(T + 4 + c))
    if TV:                             # bits 15:12 = bit 12, without a shift (0 - 1000h has them all)
        I(op("AND", "R", 0x1000))
        I(op("RSUB", "R", 0))
        I(rb(T + 4 + c), op("OR", "R", "QB"))
        I(op("AND", "R", 0xFFFF), w(T + 8 + c))
        I()
        continue
    I(op("SHL", "R", 19))
    I(op("SAR", "R", 31))
    I(op("AND", "R", 0xF000))
    I(rb(T + 4 + c), op("OR", "R", "QB"))
    I(op("AND", "R", 0xFFFF), w(T + 8 + c))
scope(None)
I(ra(T + 9), op("SHL", "QA", 16))
I(rb(T + 8), op("OR", "R", "QB"), w(VECTEST))
I(*ld(T + 10), w(VECTEST + 1))
I(out("TDONE"), jmp("D1"))

# BoxTest: the 8 corners transformed, then the 6 faces clipped (positions only)
xclear()
xrange(1, GRP, GRP + 512 - 16)
xrange(2, BOXV, BOXV + 24)
L("BOXTEST")
I(jnc("DIRTY", "BT0"))
I(call("CLIPUPD"))
L("BT0")
X0, Y0, Z0, X1, Y1, Z1 = (BOXC + k for k in range(6))
I(ra(PARAM), op("SX16", "QA"), w(X0))
I(ra(PARAM), op("SAR", "QA", 16), w(Y0))
I(ra(PARAM + 1), op("SX16", "QA"), w(Z0))
I(ra(PARAM + 1), op("SAR", "QA", 16))
I(rb(X0), op("ADD", "R", "QB"))
I(op("SX16", "R"), w(X1))
I(ra(PARAM + 2), op("SX16", "QA"))
I(rb(Y0), op("ADD", "R", "QB"))
I(op("SX16", "R"), w(Y1))
I(ra(PARAM + 2), op("SAR", "QA", 16))
I(rb(Z0), op("ADD", "R", "QB"))
I(op("SX16", "R"), w(Z1))
CORNERS = ((X0, Y0, Z0), (X1, Y0, Z0), (X1, Y1, Z0), (X0, Y1, Z0),
           (X0, Y1, Z1), (X0, Y0, Z1), (X1, Y0, Z1), (X1, Y1, Z1))
for k, cxyz in enumerate(CORNERS):
    for j, src in enumerate(cxyz):
        I(*ld(src), w(BOXV + 3 * k + j))
I(setxi(1, grp(8)))
I(setxi(2, BOXV))
I(lci(8))
scope("btx")
L("BTX")
body = xform_to(0, 1, 0, 2)
body[16] += [addx(2, 3)]
body[18] += [addx(1, 16), djnz("BTX")]
for parts in body:
    I(*parts)
scope(None)
# the corners' outcodes (into their FinalZ word)
I(setxi(1, grp(8)))
I(lci(8))
L("BTOC")
I(li(0), w(OCM), call("OCV"))
I(*ld(OCM), w(G_FZ, 1))
I(addx(1, 16), djnz("BTOC"))
FACES = ((0, 1, 2, 3), (4, 5, 6, 7), (0, 3, 4, 5), (1, 2, 7, 6), (0, 1, 6, 5), (2, 3, 4, 7))
I(li(0), w(CS))
I(w(ATT))
for face in FACES:
    I(*ld(grp(8 + face[0]) + G_FZ))
    for c in face[1:]:
        I(rb(grp(8 + c) + G_FZ), op("OR", "R", "QB"))
    I(w(OCM))
    for j, c in enumerate(face):
        I(li(grp(8 + c)), w(LA + j))
    I(call("BFACE"))
    I(jc("BIT", "BTYES", bit=0))       # R: BFACE's last result
I(li(0), out("BOX"), jmp("BTEND"))
L("BTYES")
I(li(1), out("BOX"))
L("BTEND")
I(out("TDONE"), jmp("D1"))

# one face (corner groups in LA[0..3], their outcodes in OCM): BOXF = some
# part of it is inside (every corner inside: no clipping needed)
L("BFACE")
I(ra(OCM), op("OR", "QA", 0, fl=True))
I(li(1), w(BOXF))
I(jc("Z", "BFRET"))
I(li(4), w(LN))
if CLU:
    L("BFCLW")
    I(jc("CLW", "BFCLW", bit=2))           # (bit 2, the start: the box's: clipstart 0, the groups from 16)
    I(jnc("CLW", "BFCLP", bit=3))
else:
    I(li(grp(16)), w(POOL))
    I(call("CLIP"))
    I(*ld(FARF))
    I()
    I(jnc("BIT", "BFCLP", bit=1))
I(li(1), w(BOXF))                      # the clip ran out of pool groups: inside (the object is drawn); R = 1
I(jmp("BFRET"))
L("BFCLP")
I(rb(LN), op("SLT", "ZERO", "QB"), w(BOXF))   # R: the result, for the caller
L("BFRET")
I(ret())

# ======================================================================
# lighting (CalculateLighting)
# ======================================================================
xclear()
xrange(1, 0, 128)            # the shininess table index
xrange(2, LIGHT, LIGHT + 49)  # the light's block
xrange(3, 0, 4)              # the light number
L("NORMAL")
if LUNIT:
    # the lighting unit (gpu3d_gxlight) took the normal when it was popped: texture coordinate mode 2 only
    I(ra(TEXM), op("SUB", "QA", 2, fl=True))
    I()
    I(jnc("Z", "D1"))
for k, sh in enumerate((22, 12, 2)):
    I(op("SHL", "P", sh))
    I(op("SAR", "R", 22), w(NRM + k))
# texture coordinate mode 2: RawTexCoords + ((Normal * TexMatrix) >> 21), as s16
if not LUNIT:
    I(ra(TEXM), op("SUB", "QA", 2, fl=True))
    I()
    I(jnc("Z", "NM1"))
scope("ntex")
if FF and FF_VM:
    # on lanes 0 and 1 from row 4: the texture matrix's columns times the normal, then RawTexCoords << 12
    # times 512 (RawTexCoords << 21); bits 12..43 of a lane, >> 9 as s16, as below
    for k in range(3):
        I(rb(NRM + k), vmac("VLDT" if k == 0 else "VADD", "QB"))
    I(vmac("VADD", 512))
    for c in range(2):
        I(op("PASSX", vxr(c)))
        I(op("SHR", "R", 9))
        I(op("SX16", "R"), w(TEXC + c))
else:
    for c in range(2):
        I(ra(RAWTC + c), mac("LD", "QA", 1 << 21))
        for k in range(3):
            I(ra(NRM + k), rb(TEX + 4 * k + c), mac("ADD", "QA", "QB"))
        nops(2)
        I(op("PASSX", "ACCX", sh=12), nh())
        I(op("SHR", "R", 9))                # acc >> 21 as s16: bits 21..36 of acc are bits 9..24 of this word
        I(op("SX16", "R"), w(TEXC + c))
scope(None)
if LUNIT:
    I(d1())
else:
    L("NM1")
    # normaltrans = sx11(((Normal * VecMatrix) << 9) >> 21) (32-bit)
    scope("nt")
    ins = [[nh()] for _ in range(13)]
    for c in range(3):
        for k in range(3):
            ins[3 * c + k] += [ra(NRM + k), rb(VEC + 4 * k + c), mac("LD" if k == 0 else "ADD", "QA", "QB")]
        ins[3 * c + 5] += [op("PASSX", "ACCX", sh=12)]
        ins[3 * c + 6] += [op("SX11", "R"), w(NT + c)]
    for parts in ins[:-1]:
        I(*parts)
    I(*ins[-1])
    scope(None)
    # vtxbuff = MatEmission << 14
    for c in range(3):
        I(ra(MEMI + c), op("SHL", "QA", 14), w(VB + c))




    def light():
        """one light: X2 = its block, X3 = its index (LDD/LSH)"""
        neg, tab, p2 = "LNG", "LTB", "LP2"
        scope("ld")
        # dot = sum (LightDirection * normaltrans) >> 9, each product shifted
        I(ra(LDIR, 2), rb(NT), mac("LD", "QA", "QB"))
        I(ra(LDIR + 1, 2), rb(NT + 1), mac("LD", "QA", "QB"))
        I(ra(LDIR + 2, 2), rb(NT + 2), mac("LD", "QA", "QB"))
        I(op("PASSX", "ACCX", sh=9), nh())
        I(op("ADD", "ACCX", "R", sh=9), nh())
        I(op("ADD", "ACCX", "R", sh=9, fl=True), w(T), nh())
        scope(None)
        I(op("SX11", "R"), w(LDD, 3))                       # diffdot
        I(jc("Z", neg))
        I(jc("N", neg))
        # shine = ((sx11(dot + normaltrans[2])^2 >> 10 & 0x3FF) * SpecRecip >> 8) - 512, as s14, 0..0x1FF
        I(ra(T), rb(NT + 2), op("ADD", "QA", "QB"))
        I(op("SX11", "R"))
        I(mac("LD", "R", "R"))
        I(op("PASSX", "ACCX"))             # the square (>= 0, below 2^21)
        I(op("SHR", "R", 10))
        I(op("AND", "R", 0x3FF))
        I(rb(LRECIP, 2), mac("LD", "R", "QB"))
        I(op("PASSX", "ACCX"))             # dot * SpecRecip fits in 32 bits
        I(op("SAR", "R", 8))
        I(op("SUB", "R", 512))
        I(op("MAX", "R", 0))
        I(op("SHL", "R", 18))
        I(op("SAR", "R", 18))
        I(op("MAX", "R", 0))
        I(op("MIN", "R", 0x1FF), jmp(tab))
        L(neg)
        I(li(0), w(LDD, 3))
        L(tab)
        I(w(LSH, 3))
        I(*ld(USETAB))
        I()
        I(jnc("BIT", p2, bit=0))
        I(ra(LSH, 3), op("SHR", "QA", 2))
        I()
        I(setx(1))
        I(ra(SHIN, 1), op("SHL", "QA", 1), w(LSH, 3))
        L(p2)
        # vtxbuff += (DL * diffdot) & 0xFFFFF + SL * shine + AL
        scope("lp")
        ins = [[nh()] for _ in range(15)]
        for c in range(3):
            b = 4 * c
            ins[b] += [ra(VB + c), mac("LD", "QA", 1)]
            ins[b + 1] += [ra(LDL + c, 2), rb(LDD, 3), mac("ADDM", "QA", "QB")]
            ins[b + 2] += [ra(LSL + c, 2), rb(LSH, 3), mac("ADD", "QA", "QB")]
            ins[b + 3] += [ra(LAL + c, 2), mac("ADD", "QA", 1)]
            ins[b + 6] += [op("PASSX", "ACCX"), w(VB + c)]
        for parts in ins:
            I(*parts)
        scope(None)


    # the enabled lights only: R holds the polygon attribute (its bits 0-3) for each test; a disabled
    # light costs its one test, an enabled one two more and the call (LIGHT1 reloads R before returning)
    I(*ld(CATTR))
    I()
    for k in range(4):
        I(jnc("BIT", f"LLOOP{k + 1}" if k < 3 else "LSKIP", bit=k))
        I(setxi(2, LIGHT + 16 * k))
        I(setxi(3, k), call("LIGHT1"))
        if k < 3:
            L(f"LLOOP{k + 1}")
    L("LSKIP")
    # VertexColor = min(vtxbuff >> 14, 31)
    for c in range(3):
        I(ra(VB + c), op("SHR", "QA", 14))
        I(op("MIN", "R", 31))
        I(op("SHL", "R", 12))
        I(op("OR", "R", 0xFFF), w(CURCOL + c), *((jmp("D1"),) if c == 2 else ()))

    L("LIGHT1")
    light()
    I(*ld(CATTR))
    I(ret())


# materials and light colours: DL = MatDiffuse * LightColor, AL = (MatAmbient << 9) * LightColor,
# SL = MatSpecular * LightColor, per light
def products(srcs, lights):
    """(material base, light product offset) pairs, for the given lights"""
    scope(u("prod"))
    jobs = [(src + c, LIGHT + 16 * l + dst + c, LIGHT + 16 * l + LCOL + c)
            for src, dst in srcs for l in lights for c in range(3)]
    ins = [[nh()] for _ in range(len(jobs) + 3)]
    for i, (a, d, col) in enumerate(jobs):
        ins[i] += [ra(a), rb(col), mac("LD", "QA", "QB")]
        ins[i + 3] += [op("PASSX", "ACCX"), w(d)]
    for parts in ins:
        I(*parts)
    scope(None)


def fields5(base, sh0, tgt_shift=0):
    for c in range(3):
        I(op("SHR", "P", sh0 + 5 * c))
        I(op("AND", "R", 0x1F))
        if tgt_shift:
            I(op("SHL", "R", tgt_shift), w(base + c))
        else:
            I(w(base + c))


xclear()
L("DIFAMB")
fields5(MDIF, 0)
fields5(MAMB9, 16, 9)
I(op("SHR", "P", 15))
I()
I(jnc("BIT", "DA1", bit=0))
for c in range(3):                     # bit 15: VertexColor = MatDiffuse
    I(ra(MDIF + c), op("SHL", "QA", 12))
    I(op("OR", "R", 0xFFF), w(CURCOL + c))
L("DA1")
products(((MDIF, LDL), (MAMB9, LAL)), range(4))
I(d1())

L("SPEEMI")
fields5(MSPE, 0)
fields5(MEMI, 16)
I(op("SHR", "P", 15))
I(op("AND", "R", 1), w(USETAB))
products(((MSPE, LSL),), range(4))
I(d1())

xclear()
xrange(1, 0, 49)
L("LIGHTCOL")
I(op("SHR", "P", 26))
I(op("AND", "R", 0x30))                # 16 * light
I()
I(setx(1))
for c in range(3):
    I(op("SHR", "P", 5 * c))
    I(op("AND", "R", 0x1F), w(LIGHT + LCOL + c, 1))
scope("lcol")
jobs = [(src + c, dst + c, LCOL + c) for src, dst in ((MDIF, LDL), (MSPE, LSL), (MAMB9, LAL)) for c in range(3)]
ins = [[nh()] for _ in range(len(jobs) + 3)]
for i_, (a, d, col) in enumerate(jobs):
    ins[i_] += [ra(a), rb(LIGHT + col, 1), mac("LD", "QA", "QB")]
    ins[i_ + 3] += [op("PASSX", "ACCX"), w(LIGHT + d, 1)]
for parts in ins:
    I(*parts)
scope(None)
I(d1())

# LightDirection = sx11(-((dir * VecMatrix) >> 12)); SpecRecip = (1 << 18) / den,
# den = 512 - sx11(((dir * VecMatrix[col 2]) << 9) >> 21) (0: SpecRecip 0)
L("LIGHTVEC")
I(op("SHR", "P", 26))
I(op("AND", "R", 0x30))
I()
I(setx(1))
for k, sh in enumerate((22, 12, 2)):
    I(op("SHL", "P", sh))
    I(op("SAR", "R", 22), w(T + k))
scope("lv")
for c in range(3):
    for k in range(3):
        I(ra(T + k), rb(VEC + 4 * k + c), mac("LD" if k == 0 else "ADD", "QA", "QB"))
    nops(2)
    I(op("PASSX", "ACCX", sh=12), nh(), w(T + 3))
    I(op("RSUB", "R", 0))
    if RAREOP:
        I(op("SHL", "R", 21))
        I(op("SAR", "R", 21), w(LIGHT + LDIR + c, 1))
    else:
        I(op("SX11", "R"), w(LIGHT + LDIR + c, 1))
scope(None)
if RAREOP:
    I(ra(T + 3), op("SHL", "QA", 21))
    I(op("SAR", "R", 21))
else:
    I(ra(T + 3), op("SX11", "QA"))
I(op("RSUB", "R", 512, fl=True), w(DEN))
I()
I(jc("Z", "LV0"))
I(ra(DEN), op("SAR", "QA", 31), w(ZM))
if LFU:                                                      # as 2^8 2^31 / (|den| << 21): the divider's one form (|den| <= 1536)
    I(li(-256))
    I(mac("LD", "R", 0x80000000))
    I(ra(DEN), rb(ZM), op("XOR", "QA", "QB"))
    I(rb(ZM), op("SUB", "R", "QB"))
    I(op("SHL", "R", 21))
    askd()
    I(op("OR", "ZERO", "R"), divs("D64", 32))
    I()
else:
    I(li(1 << 18))
    I(mac("LD", "R", 1))
    I(ra(DEN), rb(ZM), op("XOR", "QA", "QB"))
    I(rb(ZM), op("SUB", "R", "QB"), w(T + 4))
    I(rb(T + 4), op("OR", "ZERO", "QB"), divs("D32", 32))
waitd()
I(rb(ZM), op("XOR", "Q", "QB"))
I(rb(ZM), op("SUB", "R", "QB"), w(LIGHT + LRECIP, 1), jmp("D1"))
L("LV0")
I(li(0), w(LIGHT + LRECIP, 1), jmp("D1"))

# shininess table: 32 parameters, bytes little-endian
xclear()
L("SHININESS")
I(setxi(1, PARAM))
I(setxi(2, SHIN))
I(lci(32))
L("SHL")
I(ra(0, 1), op("AND", "QA", 0xFF), w(0, 2))
I(ra(0, 1), op("SHR", "QA", 8))
I(op("AND", "R", 0xFF), w(1, 2))
I(ra(0, 1), op("SHR", "QA", 16))
I(op("AND", "R", 0xFF), w(2, 2))
I(ra(0, 1), op("SHR", "QA", 24), w(3, 2), addx(1, 1))
I(addx(2, 4), djnz("SHL"))
I(d1())


if MS:
    xclear()
    if CM:
        # two words a clock (gpu3d_gxeng RF_W2, out PUSHH: PAIR): the position and the vector matrix beside each other.
        # Port A reads the position word (through R to the first write, as COPY16), port B the vector word, which goes to
        # the second write at the position word's address with POS -> VEC, POSST -> VECST (the engine's map)
        scope("copy2")
        L("CPYR")                      # X1 = POSST + 16 index, X2 = POS: POP, RESTORE
        for k in range(15, -1, -1):
            I(*ld(k, 1), rb(k + VECST - POSST, 1), w(k, 2), out("PUSHH"), nh())
        I(dirty(1))                    # (a clock between the last word and the next command's first read)
        I(d1())
        L("CPYS")                      # X1 = POS, X2 = POSST + 16 index: PUSH, STORE
        for k in range(15, -1, -1):
            I(*ld(k, 1), rb(k + VEC - POS, 1), w(k, 2), out("PUSHH"), nh())
        I(ret())
        scope(None)
    # CLIPL: ClipMatrix[r][c] = sum_k Pos[r][k] Proj[k][c] >> 12: lane r (rows 8-11 = Pos row r, row 12 = Pos[r][3] << 16)
    # times MB = Proj[k][c], one column an 8-clock body (5 steps: rows 8-12), bits 12..43 of the 44-bit sums (lane 0:
    # the scalar accumulator). A loop of four bodies (few distinct words: the control store's dictionaries keep their
    # size): lanes 1-3 of column c - 1 are read at 0-2 of body c (8-10 after that column's first step; the first
    # body's go to CLIP's column 3 and are rewritten), lane 0 of column c at 7.
    # Row 12 first when the translation row is beyond 16 bits (else its hi is 0 in every column and row 12 is not
    # needed): S12 + r = Pos[r][3] << 16, which lane r takes into row 12 (PFIT has Pos's column 3 within 16 bits then)
    L("CLIPL")
    if CULU:
        # the translation row within 16 bits: four steps a column (row 12 is not needed), a column every 4 clocks. Lane 0 is read
        # as it stands for its one clock (6), lanes 1-3 at 7-9 from the chain that takes their sums as the next column's first
        # step goes over them (gpu3d_gxeng CLB); absolute addresses, so no X to set
        I(setxi(1, PROJ), jc("PTF", "CLP4"))
    else:
        I(setxi(1, PROJ), jc("PTF", "CLPS"))
    for r in range(4):
        I(ra(POS + 4 * r + 3), op("SHL", "QA", 16), w(S12 + r))
    L("CLPS")
    I(setxi(3, CLIP - 1))
    I(lci(4))
    scope("clipl")
    L("CLPB")
    I(rb(0, 1), vmac("VLD", "QB"), op("PASSX", vxr(1)), w(4, 3), nh())
    I(rb(4, 1), vmac("VADD", "QB"), op("PASSX", vxr(2)), w(8, 3), nh())
    I(rb(8, 1), vmac("VADD", "QB"), op("PASSX", vxr(3)), w(12, 3), addx(3, 1), nh())
    # row 11 times the translation word's lo, row 12 (Pos[r][3] << 16) times its hi (gpu3d_gxeng ms_sp): Proj[3][c]
    # beyond 16 bits (orthographic projections' translation row); hi is 0 for a word within 16 bits
    I(rb(12, 1), vmac("VADD", "QB"), nh())
    I(rb(12, 1), vmac("VADD", "QB"), nh())
    I(addx(1, 1), nh())
    I(nh())
    I(op("PASSX", vxr(0)), w(0, 3), djnz("CLPB"), nh())
    I(op("PASSX", vxr(1)), w(4, 3), nh())
    I(op("PASSX", vxr(2)), w(8, 3), nh())
    I(op("PASSX", vxr(3)), w(12, 3), nh())
    scope(None)
    I(dirty(0), ret())
    if CULU:
        xclear()
        scope("clp4")
        L("CLP4")
        ins = [[nh()] for _ in range(4 * 4 + 6)]
        for c in range(4):
            for k in range(4):
                ins[4 * c + k] += [rb(PROJ + 4 * k + c), vmac("VADD" if k else "VLD", "QB")]
            for r in range(4):
                ins[4 * c + 6 + r] += [op("PASSX", vxr(r)), w(CLIP + 4 * r + c)]
        for i_ in ins:
            I(*i_)
        scope(None)
        I(dirty(0), ret())

if BEGT:
    # the front's BEGIN (handler 39): BEGIN's CurPolygonAttr and translucent-alpha words, in order with the polygon jobs
    xclear()
    L("BEGT")
    # (no temporaries: it runs between polygon jobs, beside the finish unit's key in T)
    I(*ld(PATTR), w(CATTR))
    I(op("SHR", "R", 16))
    I(op("ADD", "R", 1))
    I(op("AND", "R", 0x1F))                # (alpha + 1) & 31: 0 < alpha < 31 is this > 1
    I(op("SLT", "R", 2))
    I(op("XOR", "R", 1), w(TRA), jmp("D1"))

if VMM:
    # the current matrix X2 = S * X2, in place, a column at a time: new[r][c] = (sum k < 3 of S[r][k] m[k][c]) >> 12, and
    # row 3 of an affine S (column 3: 0, 0, 0, 0x1000) plus m[3][c] (its 0x1000 m[3][c] adds whole units after the shift).
    # A column's sums stand from 3 clocks after its last step until 3 after the next column's first
    def vprod(name, rows4):
        per = 6 if rows4 else 5
        ins = [[nh()] for _ in range(4 * per + 4 - (0 if rows4 else 1))]
        for c in range(4):
            b = per * c
            for k in range(3):
                ins[b + k] += [rb(4 * k + c, 2), vmac("VLDT" if k == 0 else "VADD", "QB")]
            if rows4:
                ins[b + 5] += [rb(12 + c, 2), op("ADD", vxr(3), "QB"), w(12 + c, 2)]
            for r in range(3):
                ins[b + per + r] += [op("PASSX", vxr(r)), w(4 * r + c, 2)]
        while len(ins[-1]) == 1:
            ins.pop()
        L(name)
        for i_ in ins:
            I(*i_)
        I(ret())

    xclear()
    scope("vprod")
    xrange(2, PROJ, TEX + 1)
    if not M32:
        vprod("VP43", True)
        vprod("VP33", False)
    scope(None)

    def vmul(old, sub_):
        """the mode's matrix (and VEC in mode 2) by sub_; old: the scalar products, where MFIT fails"""
        m23, m0, slow = u("v23"), u("v0"), u("vs")
        cc = "DSR" if CULU else "BIT"
        if not CULU:
            I(*ld(MMODE))
            I()
        I(jc(cc, m23, bit=1))
        I(jnc(cc, m0, bit=0))
        I(jnc("MFIT", slow, bit=1))
        I(setxi(2, POS), call(sub_))
        I(jmp("DIRTYD"))
        L(m0)
        I(jnc("MFIT", slow, bit=0))
        I(setxi(2, PROJ), call(sub_))
        I(jmp("DIRTYD"))
        L(m23)
        I(jc(cc, slow, bit=0))
        I(jnc("MFIT", slow, bit=3))
        I(setxi(2, POS), call(sub_))
        I(setxi(2, VEC), call(sub_))
        I(jmp("DIRTYD"))
        L(slow)
        for c_, o_ in old:
            I(jnc("MFIT", o_, bit=c_) if c_ else jmp(o_))

    xclear()
    if not M32:
        L("MUL44V")
        nops(3)                                # (the last parameter's write, and the affine flag after it)
        I(jnc("MFIT", "MUL44F", bit=4))        # (not affine)
        L("MUL43V")
        vmul(((8, "MUL44F"), (0, "MUL43")), "VP43")
        L("MUL33V")
        vmul(((0, "MUL33"),), "VP33")

    # mode 2: the position and the vector matrix written together (PAIR: port A's word and port B's, as CPYR)
    def vpair(name, old, x1=None):
        slow = u("ps")
        L(name)
        if CULU:                       # (the mode from the dispatcher: jc CLW 7; the last parameter's word is in the register file
            if x1 is not None:         #  when the fourth instruction from here reads it)
                I(setxi(1, x1))
            I(jc("CLW", "CPYBX" if x1 is not None else "LDBX", bit=7))
            I(jmp(old))
            return
        I(*ld(MMODE))
        I()
        I(jnc("BIT", slow, bit=1))
        I(jc("BIT", slow, bit=0))
        if x1 is not None:
            I(setxi(1, x1))
        I(setxi(2, POS), jmp("CPYB" if x1 is not None else "LDB"))
        L(slow)
        I(jmp(old))

    def pairs(name, words, x):
        scope("pair" + name)
        L(name)
        for k in range(15, -1, -1):
            I(*ld(words(k), x), rb(words(k), x), w(k, 2), out("PUSHH"), nh())
        I(dirty(1))                    # (as CPYR)
        I(d1())
        scope(None)

    xclear()
    vpair("IDENTHV", "IDENTHF", IDENT)
    vpair("LOAD44V", "LOAD44F", PARAM)
    vpair("LOAD43V", "LOAD43")
    if CULU:
        L("CPYBX")
        I(setxi(2, POS))
    pairs("CPYB", lambda k: k, 1)
    if CULU:
        L("LDBX")
        I(setxi(2, POS))
    pairs("LDB", lambda k: PARAM + 3 * (k // 4) + k % 4 if k % 4 < 3 else IDENT if k == 15 else IDENT + 1, 0)
    if CULU:
        # the stack commands and SCALE, TRANS with the mode from the dispatcher (DSR bit 0, 1 = MTX_MODE's), the address worked
        # out beside the branches: POP, RESTORE and STORE enter from the table with P shifted
        xclear()

        L("RESTV")
        I(op("AND", "R", 0x1F0), jc("DSR", "RESTV2", bit=1))
        I(op("ADD", "R", POSST), jnc("DSR", "RE0", bit=0))
        I(setxi(2, POS))
        I(setx(1), jmp("CPYR"))
        L("RESTV2")
        I(op("ADD", "R", POSST), jc("DSR", "RE3", bit=0))
        I(setxi(2, POS))
        I(setx(1), jmp("CPYR"))
        L("STOREV")
        I(op("AND", "R", 0x1F0), jc("DSR", "STOREV2", bit=1))
        I(op("ADD", "R", POSST), jnc("DSR", "ST0", bit=0))
        I(setxi(1, POS))
        I(setx(2), call("CPYS"))
        I(d1())
        L("STOREV2")
        I(op("ADD", "R", POSST), jc("DSR", "ST3", bit=0))
        I(setxi(1, POS))
        I(setx(2), call("CPYS"))
        I(d1())
        L("POPV")                      # (R = the offset << 26; PSP -= it, sign-extended)
        I(op("PASSX", "R") if TV else op("SAR", "R", 26), jc("DSR", "POPV2", bit=1))
        for l_, c_ in ((None, jnc("DSR", "PO0", bit=0)), ("POPV2", jc("DSR", "PO3", bit=0))):
            if l_:
                L(l_)
            I(rb(PSP), op("RSUB", "R", "QB"), c_)
            I(op("AND", "R", 0x3F), w(PSP))
            I(op("SHL", "R", 4))
            I(op("AND", "R", 0x1F0))
            I(op("ADD", "R", POSST))
            I(setxi(2, POS))
            I(setx(1), jmp("CPYR"))
        L("PUSHV")
        I(*ld(PSP), jc("DSR", "PUSHV2", bit=1))
        for l_, c_ in ((None, jnc("DSR", "PU0", bit=0)), ("PUSHV2", jc("DSR", "PU3", bit=0))):
            if l_:
                L(l_)
            I(op("SHL", "R", 4), c_)
            I(op("AND", "R", 0x1F0))
            I(op("ADD", "R", POSST))
            I(setxi(1, POS))
            I(setx(2), call("CPYS"))
            I(jmp("PUSHE"))
        xclear()
        if not M32:
            mdisp("SCALEV", t_call("SCALEM"), False, cc=True)
            mdisp("TRANSV", t_call("TRANSM"), True, cc=True)

if M32:
    # Every matrix product on the four lanes (gpu3d_gxeng M32: 32 x 32 bits, each lane's sum modulo 2^44, read at bits 12..43 as VXR:lane).
    # Lane r holds row r of the command's matrix S (its parameters as they are collected: rows 16-19) and of the position matrix (rows 8-11).
    # A column c of the target M (X2, in place) takes a step a row k, S[r][k] M[k][c] on every lane, so its four sums stand at once: lane 0 is
    # read three clocks after the last step, lanes 1-3 in the three clocks after the next column's load took the lanes (the chain)
    def lanes_(n, steps, reads, *end):
        ins = [[nh()] for _ in range(n)]
        for a_, *parts in steps + reads:
            ins[a_] += parts
        ins[-1] += [*end, ret()]
        return ins

    def routine(name, ins):
        """its first word also asks whether the lanes hold every parameter (MFIT). They do not when a command was cut short and the next one's
        parameters go on from it in another layout (s_seq): then they are written again from the register file, and the first step is taken again"""
        st = u("rew")
        first = [p_ for p_ in ins[0] if p_ != nh()]
        ins[0] += [jnc("MFIT", st)]
        L(name)
        for i_, parts in enumerate(ins):
            if i_ == 1:
                L(name + "_1")
            I(*parts)
        scope(None)
        L(st)
        I(call("REWR"))
        I(*first, jmp(name + "_1"))
        scope("m32")

    xclear()
    xrange(2, PROJ, TEX + 1)
    scope("m32")
    step = lambda a_, rb_, k: (a_, rb(rb_, 2), vmac("VADD" if k else "VLDT", "QB"))
    routine("VP44", lanes_(22, [step(4 * c + k, 4 * k + c, k) for c in range(4) for k in range(4)],
                           [(4 * c + 6 + r, op("PASSX", vxr(r)), w(4 * r + c, 2)) for c in range(4) for r in range(4)]))
    # a 4x3's or 3x3's column 3 is (0, 0, 0, 0x1000): three steps, and row 3 of the 4x3 takes M[3][c] in whole units after the shift
    # (its word is read in a clock without a step)
    routine("VP43", lanes_(22, [step(4 * c + (0, 2, 3)[k], 4 * k + c, k) for c in range(4) for k in range(3)],
                           [(4 * c + 6 + r, op("PASSX", vxr(r)), w(4 * r + c, 2)) for c in range(4) for r in range(3)] +
                           [(4 * c + 9, rb(12 + c, 2), op("ADD", vxr(3), "QB"), w(12 + c, 2)) for c in range(4)]))
    routine("VP33", lanes_(17, [step(3 * c + k, 4 * k + c, k) for c in range(4) for k in range(3)],
                           [(3 * c + 5 + r, op("PASSX", vxr(r)), w(4 * r + c, 2)) for c in range(4) for r in range(3)]))
    # MTX_SCALE's and MTX_TRANS's three parameters stand in lane 0, rows 16-18: M[r][c] = s[r] M[r][c], a load a clock (VLDN: the next row's),
    # and M[3][c] += sum s[k] M[k][c]
    routine("VSCL", lanes_(15, [(3 * c + r, rb(4 * r + c, 2), vmac("VLDN" if r else "VLDT", "QB")) for c in range(4) for r in range(3)],
                           [(3 * c + r + 3, op("PASSX", vxr(0)), w(4 * r + c, 2)) for c in range(4) for r in range(3)]))
    routine("VTRN", lanes_(19, [step(4 * c + (0, 1, 3)[k], 4 * k + c, k) for c in range(4) for k in range(3)],
                           [(4 * c + 6, rb(12 + c, 2), op("ADD", vxr(0), "QB"), w(12 + c, 2)) for c in range(4)]))
    # the clip matrix = the position matrix (the lanes' rows 8-11) * the projection matrix
    L("CLIPUPD")
    for parts in lanes_(22, [(4 * c + k, rb(PROJ + 4 * k + c), vmac("VADD" if k else "VLD", "QB")) for c in range(4) for k in range(4)],
                        [(4 * c + 6 + r, op("PASSX", vxr(r)), w(CLIP + 4 * r + c)) for c in range(4) for r in range(4)], dirty(0)):
        I(*parts)
    # the parameters into the lanes again: from the last down (a 4x3's words 12-15, not its own, fall on rows its words 9-11 then take)
    scope("rewr")
    L("REWR")
    for k in range(15, -1, -1):
        I(*ld(PARAM + k), w(PARAM + k), nh(), *((ret(),) if k == 0 else ()))
    scope(None)

    def mprod(name, sub_, vec=True):
        """a matrix command on the mode's matrix (DSR bits 0, 1: MTX_MODE's), and on the vector matrix in mode 2 when vec"""
        m23, m0, m3 = u("w23"), u("w0"), u("w3")
        def tgt(m):
            I(setxi(2, m), call(sub_))
        L(name)
        I(jc("DSR", m23, bit=1))
        I(jnc("DSR", m0, bit=0))
        tgt(POS)
        I(dirty(1), d1())
        L(m0)
        tgt(PROJ)
        I(dirty(1), d1())
        L(m23)
        I(jc("DSR", m3, bit=0))
        tgt(POS)
        if vec:
            tgt(VEC)
        I(dirty(1), d1())
        L(m3)
        tgt(TEX)                           # (the words the front's lanes copy, columns 0 and 1, are written well before its end)
        I(d1())

    mprod("MUL44V", "VP44")
    mprod("MUL43V", "VP43")
    mprod("MUL33V", "VP33")
    mprod("SCALEV", "VSCL", vec=False)
    mprod("TRANSV", "VTRN")
    xclear()

if SWS:
    # SORTM = the parameter until now; FATTR has the new one from here on, through the wait for the VBlank (a save state reads it).
    # At the image's end: no other address moves
    L("SWAPE")
    I(*ld(FATTR))
    I(w(SORTM))
    I(op("AND", "P", 3), w(FATTR), jmp("SWAP"))

if __name__ == "__main__":
    root = os.path.join(os.path.dirname(__file__), "..", "..")
    # TV: the addresses the hardware enters (gpu3d_gxeng TG3): the handlers the front leaves to the microcode (0, 14-22, 24, 26-29 and
    # 32 are the front's or the hardware's), BEGIN's token, DPARAM, RESET and the polygon job's entry and return (the engine
    # compares upc with the return's: a word of its own). Handler h stands at {h[2], !h[1], h[0], h[5], h[3], h[4], 0000}: every
    # routine but BOX_TEST's has room behind its entry, and that one 96 words (a routine cut in two needs a jump, a value more
    # in a dictionary)
    def tv_h(h):
        return ((h & 7 ^ 2) << 3 | (h >> 5 & 1) << 2 | (h >> 3 & 1) << 1 | (h >> 4 & 1)) << 4
    TV_H = [*range(1, 14), 23, 25, 30, 31, 33, 34, 35, 36, 37, 39]
    TV_K = {"RESET": 0x130, "DPARAM": 0x170, "SUBPR": 0x171, "SUBPC": 0x172}
    # the lighting unit's register-file addresses, and the commands the engine may dispatch while it
    # works (gpu3d_gxeng LUNIT): none of them writes what it reads (NOP, TEXCOORD, the VTX commands,
    # POLYGON_ATTR, TEXIMAGE_PARAM, PLTT_BASE, END_VTXS)
    lu_safe = sum(1 << HT[c] for c in [0x00] + list(range(0x22, 0x2C)) + [0x41])
    lu = [f"    localparam logic [10:0] LU_A_{k} = 11'h{globals()[k]:03X};"
          for k in ("VEC", "CATTR", "USETAB", "MEMI", "CURCOL", "LIGHT", "SHIN")]
    lu += [f"    localparam int LU_{k} = {globals()[k]};" for k in ("LDIR", "LRECIP", "LDL", "LSL", "LAL")]
    lu += [f"    localparam logic [10:0] VF_A_{k} = 11'h{globals()[k]:03X};" for k in ("KT", "KB", "WOR", "DEG", "IDX", "IDXB")]
    lu += [f"    localparam int VF_{k} = {globals()[k]};" for k in ("G_C", "G_W", "G_T", "G_FX", "G_FY", "G_W1")]
    lu += [f"    localparam logic [10:0] FF_A_{k} = 11'h{globals()[k]:03X};" for k in ("CURCOL", "TEXC", "RAWTC", "TEXM", "CLIP", "TEX", "CURV", "PROJ", "POS", "S12")]
    if FF:
        P_.assemble()                  # SUBV's address in this image (the FF run writes the package last)
    lu += [f"    localparam logic [10:0] FF_A_SUBV = 11'h{P_.labels['SUBV'] if FF else 0:03X};"]
    # PU: the polygon unit's snooped words, the dispatcher's fast vertex entry and the trivial-reject planes
    lu += [f"    localparam logic [10:0] PU_A_{k} = 11'h{globals()[k]:03X};" for k in ("PMODE", "VNIP", "NCONS", "LSREUSE", "SLOT")]
    # CM: the polygon unit's commit also snoops POOL (moved from the first clip group: the polygon was clipped)
    lu += [f"    localparam logic [10:0] CL_A_OCM = 11'h{OCANY:03X};", f"    localparam logic [10:0] PU_A_POOL = 11'h{POOL:03X};", f"    localparam logic [10:0] PU_POOL0 = 11'h{grp(NSLOTGRP):03X};"]
    lu += [f"    localparam logic [10:0] PX_A_POSTEST = 11'h{POSTEST:03X};"]     # GX_PAR TEST: the test results' words
    # GX_PAR FU: the finish unit's snooped and read words, the key's word (T) and FinalZ's group word
    lu += [f"    localparam logic [10:0] FU_A_{k} = 11'h{globals()[k]:03X};"
           for k in ("LA", "LN", "CS", "CSP", "FATTR", "VP", "TEXPAL", "FACING", "TEXP", "TRT", "TRA", "T")]
    lu += [f"    localparam int FU_G_{k} = {globals()['G_' + k]};" for k in ("P", "FZ")]
    lu += [f"    localparam logic [10:0] PU_A_SUBP = 11'h{P_.labels['SUBP'] if PU else 0:03X};",   # (the split's polygon jobs)
           f"    localparam logic [10:0] PU_A_SUBPC = 11'h{P_.labels['SUBPC'] if PU else 0:03X};",
           f"    localparam logic [10:0] PU_A_SV1 = 11'h{P_.labels['SV1'] if PU else 0:03X};",
           f"    localparam logic [5:0] PU_TRIVM = 6'h{TRIVM:02X};"]
    lu += [f"    localparam logic [5:0] FF_HCOLOR = 6'd{HT[0x20]};", f"    localparam logic [5:0] FF_HTEXC = 6'd{HT[0x22]};"]
    lu += [f"    localparam logic [5:0] PX_HBOX = 6'd{HT[0x70]};"]       # (the split: BOX_TEST writes groups 6-7, BOXV)
    # (the split: POS_TEST and VEC_TEST write POSTEST, group 7's words 8-13)
    lu += [f"    localparam logic [5:0] PX_HPOS = 6'd{HT[0x71]};", f"    localparam logic [5:0] PX_HVEC = 6'd{HT[0x72]};"]
    lu += [f"    localparam logic [5:0] FF_HV{k} = 6'd{HT[c]};" for k, c in (("16", 0x23), ("10", 0x24), ("XY", 0x25), ("XZ", 0x26), ("YZ", 0x27), ("DF", 0x28))]
    # TG3's image (gpu3d_gxrom_up<PAR>mt): its entry addresses, the handlers a DISP enters and where they stand
    lu += [f"    localparam logic [10:0] TV_A_{k} = 11'h{v:03X};" for k, v in TV_K.items()]
    lu += [f"    localparam logic [63:0] TV_HS = 64'h{sum(1 << h for h in TV_H):016X};",
           "    function automatic [10:0] tv_h(input [5:0] h);",
           "        tv_h = {1'b0, h[2], !h[1], h[0], h[5], h[3], h[4], 4'd0};",
           "    endfunction"]
    lu += [f"    localparam logic [63:0] LU_SAFE = 64'h{lu_safe:016X};",
           f"    localparam logic [5:0] LU_HNORMAL = 6'd{HT[0x21]};"]
    DICT_GROUPS = [[("A", f) for f in ("tgt", "ra", "rax", "rb", "wa", "we")] +
                   [("B", f) for f in ("xs", "ys", "aop", "ma", "xsh", "out", "dv")],
                   [("A", f) for f in ("nx", "cond", "rbx", "wx", "xop", "xarg")] +
                   [("B", f) for f in ("fl", "imi", "mb", "acc")]]
    # D5 (docs/geom-area-2.md): MS's image in three groups (a local search over field partitions, cost = M10K then
    # index bits, scratch d5/search.py): tgt 247 x 40 (1 M10K), 500 x 40 and 460 x 39 (2 + 2), index ROM 2048 x 26
    # (6): 12 M10K where the two groups took 14 (rs 4, 1024 x 79 8, 256 x 34 1, imt 1)
    DICT_GROUPS3 = [[("A", f) for f in ("nx", "tgt", "wx")] + [("B", f) for f in ("ma", "out")],
                    [("A", f) for f in ("cond", "rb", "rbx", "wa", "we", "xarg")] + [("B", f) for f in ("ys", "dv")],
                    [("A", f) for f in ("ra", "rax", "xop")] + [("B", f) for f in ("xs", "aop", "fl", "imi", "mb", "acc", "xsh")]]
    # PU_CM's image (the clip's two half-plane loops, the pair copies, no MAX / MIN / SX11) has groups of its own: a search
    # over this image gives 122 x 20 (1 M10K), 505 x 60 (3), 503 x 39 (2) and an index ROM of 2048 x 25 (5): 12 with imt
    DICT_GROUPS3C = [[("A", f) for f in ("rax", "rbx", "wx")] + [("B", f) for f in ("dv", "imi", "out")],
                     [("A", f) for f in ("cond", "nx", "tgt", "wa", "we", "xarg", "xop")],
                     [("A", f) for f in ("ra", "rb")] + [("B", f) for f in ("acc", "aop", "fl", "ma", "mb", "xs", "xsh", "ys")]]
    if PAR:
        # the package and the test bench's addresses are FF's: the entry points must match its image
        ffl = {}
        for ln_ in open(os.path.join(root, "build/geom/ucode_uf.labels")):
            a_, k_ = ln_.split()
            ffl.setdefault(k_, int(a_))
        for k_ in ("SUBV", "SV1", "SUBP", "SUBPC", "SUBPR") if not TV else ():      # (TV: laid out again, with SUBPC and SUBPR at FF's)
            assert P_.labels[k_] == ffl[k_], f"PAR image: {k_} at {P_.labels[k_]:#x}, FF's at {ffl[k_]:#x}"
    else:
        isa.gen_pkg(os.path.join(root, "rtl/gpu3d/gpu3d_gxu_pkg.sv"), lu)
    us = f"_up{PAR}" + ("m" if MS else "") + ("x" if M32 else "t" if TV else "u" if CULU else "l" if CLU else "v" if VMM else "f" if FBS else "c" if CM else "") + ("n" if LFU and not M32 else "") if PAR else "_uf" if FF else "_uw" if VFIN == 2 else "_uv" if VFIN else "_ul" if LUNIT else "_us" if USORT else ""
    # the image's words through its entries alone, laid out again (asm.py compact)
    TV_ROOTS = {**{tv_h(k): k for k in TV_H}, TV_K["RESET"]: 40, TV_K["DPARAM"]: 38, TV_K["SUBPR"]: "SUBPR", TV_K["SUBPC"]: "SUBPC"} if TV else None
    # its dictionaries: parts of the address and operand fields apart, and three bits in the index ROM itself (a search over
    # field partitions, cost = M10K then index bits)
    DICT_GROUPST = [[("A", "ra"), ("A", "rax"), ("A", "rb", 0, 4), ("A", "wa", 0, 4)] +
                    [("B", f) for f in ("aop", "fl", "imi", "xs", "xsh", "ys")],
                    [("A", f) for f in ("cond", "nx", "rbx", "tgt", "xarg", "xop")] + [("A", "rb", 4, 7), ("A", "wa", 4, 7)] +
                    [("B", f) for f in ("acc", "ma", "mb", "out", "dv")]]
    def dump_words(words, bs, aw, bw):
        """GX_DUMP: the image's words as numbers, one field a column (dsearch.cpp's input)"""
        if not os.environ.get("GX_DUMP"):
            return
        OA_, OB_ = isa.offsets(isa.SLICE_A), isa.offsets(isa.SLICE_B)
        fs = [("A", n_, OA_[n_]) for n_ in OA_] + [("B", n_, OB_[n_]) for n_ in OB_]
        val = [[((a_ if s_ == "A" else b_) >> o_) & ((1 << w_) - 1) for s_, _, (o_, w_) in fs] for (a_, _), b_ in zip(words, bs)]
        nx_, tg_ = [f[1] for f in fs].index("nx"), [f[1] for f in fs].index("tgt")
        to = {v[tg_] for v in val if isa.ENUMS["NX"][v[nx_]] not in ("NEXT", "RET")}
        with open(os.environ["GX_DUMP"], "w") as f_:
            f_.write(f"{len(val)} {len(fs)}\n" + " ".join(("b_" if s_ == "B" else "") + n_ for s_, n_, _ in fs) + "\n")
            for p_, v in enumerate(val):
                f_.write(f"{int(p_ in to)} " + " ".join(map(str, v)) + "\n")
    if M32:
        # a matrix command whose table slot only jumps is entered at its first word: a clock less
        ROOTS_, got = P_.direct({a_: h_ for a_, h_ in TV_ROOTS.items() if h_ in range(1, 14)})
        TV_ROOTS.update(ROOTS_)
        print("entered past their table slot: handlers " + " ".join(f"{k}" for k in sorted(got)))
        # what gpu3d_gxeng leaves out for this image: conditions its words must not test (M3X: 1 there), and X1..X3 as a DISP leaves
        # them: a word may read an index register only after a SETX, SETXI or ADDX of its own handler
        P_.assemble()
        ok = {isa.ENUMS["C"].index(c_) for c_ in ("Z", "N", "LT", "BIT", "MREQ", "SWAPGO", "DIRTY", "DSR", "SDRAW", "PTRIV", "FRUN", "MFIT", "DSC", "CLW")}
        P_.x_defined([P_.resolve(v) for v in TV_ROOTS.values()], P_.resolve("RESET"), ok)
    n, pads = P_.emit(os.path.join(root, f"rtl/gpu3d/gpu3d_gxrom{us}.sv"), dump=dump_words, depth=1024 if TV else int(os.environ.get("GX_DEPTH", 2048)),
                      module=f"gpu3d_gxrom{us}",
                      # FF: also as an index ROM plus dictionaries (gpu3d_gxrom_ufd, docs/space-gxdict.md) with
                      # the engine's fixed entry points (gpu3d_gxeng RESET, DPARAM, FF_A_SUBV, PU_A_SV1)
                      roots=TV_ROOTS, own=(TV_K["SUBPR"],) if TV else (), raw=[("A", "we"), ("A", "wx")] if TV else (),
                      hmap={h: tv_h(h) for h in TV_H} if TV else None, dict_pcs=TV_K if TV else
                               {"RESET": 40, "DPARAM": 38, "SUBV": P_.labels["SUBV"],
                                "SV1": P_.labels["SV1"], "SUBP": P_.labels["SUBP"],
                                # SPLIT: a polygon token's DISP enters the job at SUBPC with SUBPR (SUBP + 1) as its return
                                "SUBPC": P_.labels["SUBPC"], "SUBPR": P_.labels.get("SUBPR", P_.labels["SUBP"])} if FF else None,
                      # the fields in two dictionaries by how often they vary together, not by slice
                      # (docs/geom-area-2.md): 1022 x 80 and 248 x 35 (8 + 1 M10K, 18 index bits) where
                      # A and B were 961 x 80 and 312 x 35 (8 + 2, 19)
                      dict_groups=(DICT_GROUPST if TV else DICT_GROUPS3C if CM else DICT_GROUPS3 if MS else DICT_GROUPS) if FF else None,
                      index_shifts=PAR >= 2)
    os.makedirs(os.path.join(root, "build/geom"), exist_ok=True)
    with open(os.path.join(root, f"build/geom/ucode{us}.labels"), "w") as f:
        for k, v in sorted(P_.labels.items(), key=lambda x: x[1]):
            f.write(f"{v} {k}\n")
    # register-file addresses for the test bench
    with open(os.path.join(root, "build/geom/ucode.h" if not PAR else f"build/geom/ucode{us}.h"), "w") as f:
        for k in ("IDENT", "CURV", "SLOT", "GRP", "PMODE", "MMODE", "CATTR", "VNIP", "NCONS", "LSREUSE",
                  "NP", "NV", "LA", "LN", "CS", "CURCOL", "TEXC"):
            f.write(f"#define RF_{k} {globals()[k]:#x}\n")
    print(f"{'PAR: ' if PAR else 'FF: ' if FF else 'VFIN-lite: ' if VFIN == 2 else 'VFIN: ' if VFIN else 'LUNIT: ' if LUNIT else 'USORT: ' if USORT else ''}{n} microinstructions ({pads} hazard NOPs), last address {max(P_.at):#x}, {len(P_.imm_tab)} distinct immediates")
    if not FF and VFIN != 2:
        import subprocess
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1" if USORT else "0",
                                                            GX_VFIN="2" if VFIN else "1" if LUNIT else "0",
                                                            GX_FF="0"), check=True)
    if VFIN == 2 and not FF:
        # last, so its package is the one left: the FF image, on the full VFIN chain
        import subprocess
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2",
                                                            GX_FF="1"), check=True)
        # then the GX_PAR images, one per step count (FF's entry points and package)
        for n_ in range(1, PAR_MAX + 1):
            subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2",
                                                                GX_FF="1", GX_PAR=str(n_)), check=True)
        # and MS's image (gpu3d_gxrom_up<PAR_MAX>m), then CM's (gpu3d_gxrom_up<PAR_MAX>mc)
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2",
                                                            GX_FF="1", GX_PAR=str(PAR_MAX), GX_MS="1"), check=True)
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2",
                                                            GX_FF="1", GX_PAR=str(PAR_MAX), GX_MS="1", GX_CM="1"), check=True)
        # and the beat-store-only finish words' (gpu3d_gxrom_up<PAR_MAX>mf)
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2",
                                                            GX_FF="1", GX_PAR=str(PAR_MAX), GX_MS="1", GX_CM="1", GX_FBS="1"), check=True)
        # and for the finish unit with its own vertex store (gpu3d_gxrom_up<PAR_MAX>mfn)
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_LFU="1",
                                                            GX_FF="1", GX_PAR=str(PAR_MAX), GX_MS="1", GX_CM="1", GX_FBS="1"), check=True)
        # (and the same beside the whole engine's units: gpu3d_gxrom_up<PAR_MAX>mtn)
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_VMM="1", GX_CLU="1", GX_CULU="1", GX_TG3="1", GX_LFU="1",
                                                            GX_FF="1", GX_PAR=str(PAR_MAX), GX_MS="1", GX_CM="1", GX_FBS="1"), check=True)
        # (and that with every matrix product on lanes of 32-bit words: gpu3d_gxrom_up<PAR_MAX>mx)
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_VMM="1", GX_CLU="1", GX_CULU="1", GX_TG3="1", GX_LFU="1", GX_M32="1",
                                                            GX_FF="1", GX_PAR=str(PAR_MAX), GX_MS="1", GX_CM="1", GX_FBS="1"), check=True)
        # (and what is left of that for a one-adder ALU: gpu3d_gxrom_up<PAR_MAX>my)
        subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "narrow.py")], check=True)
        # (and that for its lanes as chains of DSP blocks, DSA: gpu3d_gxrom_up<PAR_MAX>mz)
        subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "narrow.py"), "-dsa"], check=True)
        # (CM2: VIEWPORT, SHININESS and a BOX_TEST outside the view in fewer words: gpu3d_gxrom_up<PAR_MAX>mz2)
        subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "narrow.py"), "-dsa", "-cm2"], check=True)
        # (PSW: with CM2, a swap's sort before its VBlank: gpu3d_gxrom_up<PAR_MAX>mz3)
        subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "narrow.py"), "-dsa", "-cm2", "-psw"], check=True)
        subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "narrow.py"), "-dsa", "-cm2", "-psw", "-cm3"], check=True)
        subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "narrow.py"), "-dsa", "-cm2", "-psw", "-cm3", "-fill"], check=True)
        subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "narrow.py"), "-dsa", "-cm2", "-psw", "-cm3", "-fill", "-boxt"], check=True)
        subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "narrow.py"), "-dsa", "-cm2", "-psw", "-cm3", "-fill", "-boxt", "-f230"], check=True)
        # and with the vector products (gpu3d_gxrom_up<PAR_MAX>mv)
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_VMM="1",
                                                            GX_FF="1", GX_PAR=str(PAR_MAX), GX_MS="1", GX_CM="1", GX_FBS="1"), check=True)
        # and with the clip unit (gpu3d_gxrom_up<PAR_MAX>ml)
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_VMM="1", GX_CLU="1",
                                                            GX_FF="1", GX_PAR=str(PAR_MAX), GX_MS="1", GX_CM="1", GX_FBS="1"), check=True)
        # and with the cull unit (gpu3d_gxrom_up<PAR_MAX>mu)
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_VMM="1", GX_CLU="1", GX_CULU="1",
                                                            GX_FF="1", GX_PAR=str(PAR_MAX), GX_MS="1", GX_CM="1", GX_FBS="1"), check=True)
        # and without a vertex path (gpu3d_gxrom_up<PAR_MAX>mt)
        subprocess.run([sys.executable, __file__], env=dict(os.environ, GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_VMM="1", GX_CLU="1", GX_CULU="1", GX_TG3="1",
                                                            GX_FF="1", GX_PAR=str(PAR_MAX), GX_MS="1", GX_CM="1", GX_FBS="1"), check=True)
