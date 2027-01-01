"""NALU (gpu3d_gxeng): the whole engine's microcode for its narrow ALU, gpu3d_gxrom_up<PAR>my (run by ucode.py; with -dsa
gpu3d_gxrom_up<PAR>mz, the same for its DSA, whose single steps have lane 0 alone).

What the units (gpu3d_gxfront, gxlight3, gxfin, gxcull1, gxclip) and the lanes of 32-bit words (M32) leave to the microcode
needs no 32-bit ALU: addresses, counts, bytes and flags fit in 17 bits, and every wider value is copied or comes from the
lanes. R's low 17 bits come from one adder with four operations, its high 15 bits from a select of their own:

    md  0  X + Y            X  0 PS (a register named by ps, or 0)   uh  0 zero
        1  X + (R & Y)         1 QA                                      1 QA
        2  (R & ~X) + Y        2 VXR (a lane's sum, as xsh names it)     2 VXR
        3  Y - R               3 P                                       3 P
    Y: 17 bits of the word itself

R is no operand above bit 16: a word that needs the high part writes it at once. Shifts, field extraction and products of the
test commands are lane steps: with a constant 2**n as the factor a lane's sum reads a field out of a word ([39:24], sign
extended, or [43:12]). Port B feeds the lanes and the pair copies only.

Index registers: X1 takes the matrix read's selector, X2 a matrix stack address of R; LEA (SETXI's code) the port-A address
with its own index: a word that uses it reads no QA. Conditions are single bits (isa.NCOND), no flags.
"""
import os
import sys

import asm
import isa
from asm import E, call, dirty, disp, djnz, jmp, lci, nh, ra, rb, ret, w

DSA = "-dsa" in sys.argv[1:]
# CM2 (with DSA; gpu3d_gxrom_up<PAR>mz2): VIEWPORT and SHININESS store their parameters as they come, BOX_TEST ends at once when all eight
# corners are outside one plane and says so (gpu3d_gxfront BOXO: the DS takes 103 cycles then, else 257). CM2_MUT: planted bugs
CM2 = "-cm2" in sys.argv[1:]
CM2_MUT = os.environ.get("GX_CM2_MUT", "")
assert DSA or not CM2
# PSW (with CM2; gpu3d_gxrom_up<PAR>mz3): a SWAP_BUFFERS sorts its polygons at once, before the VBlank it waits for: the order goes to the
# store's other bank, so only the swap itself and SOD wait. After the VBlank a few clocks for the 4,400 of the sort, in which the next
# frame's commands waited (the DS starts them at once: gxtime). PSW_MUT: a planted bug
PSW = "-psw" in sys.argv[1:]
PSW_MUT = os.environ.get("GX_PSW_MUT", "")
assert CM2 or not PSW
# CM3 (with PSW; gpu3d_gxrom_up<PAR>mz4): the last four slow commands at the DS's rate. IDENTITY of the position matrix leaves the clip matrix
# made (the projection itself), within its own 19 cycles; SHININESS's copy without its loop; POS_TEST's vertex comes from the dispatcher's
# latch as a VTX_16's does, so its products begin at once; VEC_TEST's three sums come from a chain over the vector matrix (its copy: gpu3d_gxeng
# g_ds, group 6) with the parameter's fields as the factors, and its results' RAM packs them (g_tres). CM3_MUT: planted bugs
CM3 = "-cm3" in sys.argv[1:]
CM3_MUT = os.environ.get("GX_CM3_MUT", "")
assert PSW or not CM3
# FILL (with CM3; gpu3d_gxrom_up<PAR>mz5): Fill Screen, a view 6/5 as high. While the condition FILL holds (gpu3d_gxeng: the option, taken at the
# last swap, and a projection with a perspective) CLIPUPD multiplies the clip matrix's y column by 3413/4096 (5/6), 21 clocks more. The way out
# is taken a word before the last, so the update is as long as before when it does not hold. IDENTITY's own clip matrix does not count then
# (dirty 4). FILL_MUT: planted bugs
FILL = "-fill" in sys.argv[1:]
FILL_MUT = os.environ.get("GX_FILL_MUT", "")
assert CM3 or not FILL
# BOXT (with FILL; gpu3d_gxrom_up<PAR>mz6): a BOX_TEST takes the DS's time (ds-rules R208, 816 boxes measured; the rule as NDS_MiSTer 1604cd0651,
# gpu3d_gxclip.sv, has it): all six faces are done whatever comes out, 13 cycles and for each
#   15       out: beyond a plane and cut by none, or cut by the far plane without the attribute
#   38       in (the second 42, the fourth 50)
#   else     22, 3 for each corner that comes to an axis (z, y, x), 10 for each new one, 9 for each left: the clip unit counts it, into LN
# The timing model waits at the test for the sum. BOXT_MUT: planted bugs
BOXT = "-boxt" in sys.argv[1:]
BOXT_MUT = os.environ.get("GX_BOXT_MUT", "")
assert FILL or not BOXT
# F230 (with FILL and BOXT; gpu3d_gxrom_up<PAR>mz7): Fill Screen with 230 real lines (docs/results/fill-230-20261231): the y column times 192/230 as
# 13677/16384 (the lane's sum taken two bits higher: lane 1's select 5 is [43:14] then, gpu3d_gxeng F230), and gpu3d_gxfin makes the line with a
# viewport of 230 lines: the DS's line + 19. F230_MUT: planted bugs
F230 = "-f230" in sys.argv[1:]
F230_MUT = os.environ.get("GX_F230_MUT", "")
assert BOXT or not F230
_A, _N = isa.offsets(isa.SLICE_A), isa.offsets(isa.SLICE_N)
NPS = {n: i for i, n in enumerate(isa.NPS)}
M17 = 0x1FFFF

# the register file (ucode.py's map)
PROJ, POS, VEC, TEX, CLIP, IDENT, T = 0x000, 0x010, 0x020, 0x030, 0x040, 0x050, 0x060
SN, SK, SO, SUM = 0x067 if CM3 else 0x068, 0x069, 0x06A, 0x06B     # (CM3: words the products' copy, gpu3d_gxeng g_ds, does not keep: the front may take a TEXCOORD beside the sort)
PARAM, KT, PROJST, TEXST = 0x080, 0x0A0, 0x0B0, 0x0C0
MMODE, PMODE, PATTR, CATTR, TEXPAL, PSP, VNIP, NCONS, SWPAR = 0x0D0, 0x0D1, 0x0D2, 0x0D3, 0x0D6, 0x0D7, 0x0D8, 0x0D9, 0x0DD
SORTM = 0x0DC                          # the parameter before the last SWAP_BUFFERS: a list is sorted by it (R209, ucode.py SWS)
LSREUSE, LN, OCM, POOL, CSP = 0x0E4, 0x0E6, 0x0E7, 0x0E9, 0x0ED
CURV, CURCOL, VP, SLOT, LA, SHIN = 0x148, 0x14B, 0x167, 0x16B, 0x171, 0x180
G = 0x200
POSTEST, VECTEST = 0x278, 0x27C
POOL0 = 0x280
# constants made at reset: powers of two for the lanes' factors (K16 K20 K24 K28 and K30 through the lanes themselves)
K16, K20, K24, K28, K30, K8, K1, K9, K10, KF = KT, KT + 2, KT + 4, KT + 6, KT + 9, KT + 10, KT + 11, KT + 12, KT + 13, KT + 14
K56 = KT + 15                          # (FILL) 5/6 (F230: 192/230)
K12, KZ = IDENT, IDENT + 1             # 0x1000 and 0: the identity's own words


class NProg(asm.Prog):
    ALU = ("md",)
    # (by the old conditions' names at these codes: every one of isa.NCOND only selects the next word)
    PLAIN = tuple(isa.ENUMS["C"][c] for c in isa.NCOND.values()) + ("DIRTY", "MFIT")

    @staticmethod
    def nop_fields():
        return {"md": 1, "y": M17}

    @staticmethod
    def passes_r(f):
        return f.get("md") == 1 and f.get("y") == M17 and not (f.get("xl") or f.get("ps") or f.get("uh"))

    @staticmethod
    def reads_r_at_issue(f):
        return f.get("xop") == E["X"]["SETX"] and f.get("xarg", 0) & 3 == 2 or \
            f.get("nx") in (E["NX"]["JC"], E["NX"]["JNC"]) and f.get("cond") in [isa.NCOND[c] for c in ("R16", "R0", "R12", "R13")]

    def succ(self, a, it, ret_sites, table):
        if it.f.get("nx", 0) != E["NX"]["DISP"]:
            return super().succ(a, it, ret_sites, [])
        return [self.resolve(l) for l in {*self.entries, it.f["tgt"]}]

    @classmethod
    def effects(cls, it):
        f, xr = it.f, it.xr
        reads, writes = [], []

        def rd(a, x):
            k = cls.rf_key(a, x, xr)
            reads.append(k)
            if k[1] < PARAM + 32 and PARAM < k[2] and not f.get("pok"):
                reads.append(("PAR",))
        lea = f.get("xop") == E["X"]["SETXI"]
        if 1 in (f.get("xl"), f.get("uh")):
            assert not lea, f"{it.where}: QA beside LEA"
            rd(f.get("ra", 0), f.get("rax", 0))
        acc, o = f.get("acc", 0), f.get("out", 0)
        if acc and not f.get("mb") or o == E["O"]["PUSHH"]:
            assert not (acc and o == E["O"]["PUSHH"]), f"{it.where}: port B twice"
            rd(f.get("rb", 0), f.get("rbx", 0))
        for lo, hi in f.get("lr", ()):                     # the words whose lane copies this step reads
            reads.append(("RF", lo, hi))
        if 2 in (f.get("xl"), f.get("uh")):
            reads.append(("VACC",))
        ps = isa.NPS[f.get("ps", 0)]
        sm = isa.SM[f["xsh"]] if o == E["O"]["KEY"] else None
        if ps in ("SBL", "SCT") or sm == "COMMIT":
            reads.append(("SB",))
        if ps in ("SYB", "SNX"):
            reads.append(("SP",) if ps == "SYB" else ("SPN",))
        nx = f.get("nx", 0)
        if nx in (E["NX"]["JC"], E["NX"]["JNC"]) and f["cond"] == E["C"]["MREQ"]:
            reads.append(("MR",))
        if f.get("we"):
            writes.append((cls.rf_key(f.get("wa", 0), f.get("wx", 0), xr), asm.LAT_RF))
        if nx == E["NX"]["DISP"]:
            writes.append((("PAR",), asm.LAT_RF))
        if acc:
            writes.append((("VACC",), asm.LAT_ACC))
        if o == E["O"]["MRES"]:
            writes.append((("MR",), asm.LAT_MR))
        if sm == "RB":
            writes.append((("SB",), asm.LAT_SM))
        if sm == "RP":
            writes += [(("SP",), asm.LAT_SM), (("SPN",), asm.LAT_SM + 1)]
        return reads, writes

    def encode(self, it):
        f = {k: v for k, v in it.f.items() if k not in ("nh", "pok", "lr")}
        if f.get("nx") == E["NX"]["DISP"]:                 # (a collected parameter's write: R = P, all 32 bits)
            for k in ("we", "wa", "wx", "acc", "out"):
                if f.get(k, 0):
                    raise ValueError(f"{it.where}: DISP cannot also use {k}")
            f.update(xl=3, uh=3, md=0, y=0, ps=0)
        r = {}
        for s, off in (("a", _A), ("b", _N)):
            r[s] = 0
            for k, (o, wd) in off.items():
                v = self.resolve(f.pop(k, 0))
                if v < 0 or v >> wd:
                    raise ValueError(f"{it.where}: {k}={v} out of range")
                r[s] |= v << o
        if f:
            raise ValueError(f"{it.where}: unknown fields {sorted(f)}")
        return r["a"], r["b"]

    def strict(self):
        """the hand-scheduled routines' own reads (nh: assemble() leaves them alone) against their own writes: none too early
        (words named without an index register; not the lanes' sums, read while later steps are on their way)"""
        def conflict(r, w):
            return r[0] != "VACC" and asm.Prog.conflict(r, w) and (r[0] != "RF" or r[2] - r[1] <= 4 and w[2] - w[1] <= 4)
        keep = {a: it.f.pop("nh") for a, it in self.at.items() if "nh" in it.f}
        self.conflict = conflict
        need = self.check()
        del self.conflict
        for a in keep:
            self.at[a].f["nh"] = 1
        if need:
            raise ValueError("read too early: " + "; ".join(f"{self.at[a].where} by {n}" for a, n in sorted(need.items())))

    def emit(self, path, depth, module, roots, own, hmap, pcs, groups, raw):
        self.assemble()
        self.strict()
        aw, bw = isa.width(isa.SLICE_A), isa.width(isa.SLICE_N)
        fill = self.encode(asm.Ins(self.nop_fields(), "nop"))
        old = [self.encode(self.at[a]) if a in self.at else fill for a in range(2048)]
        roots = {r: self.resolve(v) for r, v in roots.items()}
        words, moved, st = self.compact(old, roots, depth, own)
        st["pairs"] = self.same_flow(old, roots, words, own)
        words = [x if x is not None else words[min(roots)] for x in words]
        self.labels = {k: moved[v] for k, v in self.labels.items() if v in moved}
        lines = [f"// Generated by tools/gxasm (narrow.py{' -dsa' if DSA else ''}): the geometry engine's control store for the narrow ALU (gpu3d_gxeng NALU{', DSA' if DSA else ''})."]
        lines += self.emit_dict(module, words, [b for _, b in words], aw, bw, None, pcs, groups, raw, hmap, sb=isa.SLICE_N)
        open(path, "w").write("\n".join(lines) + "\n")
        self.words, self.compacted = words, st
        return st


P_ = NProg()
P_.precise_ret = True
P_.org(0, fixed=False)
_scope = None


def I(*parts):
    fr = sys._getframe(1)
    while fr.f_code.co_name in ("lanes44", "mprod", "copies"):
        fr = fr.f_back
    P_.scope = _scope
    P_.ins(*parts, *([nh()] if _scope else []), where=f"narrow.py:{fr.f_lineno}")


def L(n):
    P_.label(n)


def scope(n, **xr):
    """words of one hand-scheduled routine: their own pending writes don't pad them (gpu3d_gxeng checks every read against the
    writes on their way); xr: what the index registers hold in it"""
    global _scope
    _scope = n
    P_.xr = {int(k[1]): v for k, v in xr.items()}


def _alu(md, y=0, xl=0, uh=0, ps=0):
    return {"md": md, "y": y & M17, "xl": xl, "uh": uh, "ps": ps}


# R = ...
def li(v):             return _alu(0, v)                                   # v (17 bits)
def cp(a, x=0):        return {**ra(a, x), **_alu(0, 0, 1, 1)}             # a register-file word
def par():             return _alu(0, 0, 3, 3)                             # P
def vx(l):             return {**_alu(0, 0, 2, 2), "xsh": l}               # lane l's sum [43:12]
def vs(l):             return {**_alu(0, 0, 2, 2), "xsh": l + 4}           # lane l's sum [39:24], sign extended
def vsmask(l, m):      return {**_alu(1, m, 0, 2), "xsh": l + 4}           # R & m, its high part lane l's again
def ps(n, v=0):        return _alu(0, v, ps=NPS[n])                        # a register + v
def psadd(n):          return _alu(1, M17, ps=NPS[n])                      # a register + R
def andi(v):           return _alu(1, v)                                   # R & v
def addi(v):           return _alu(2, v)                                   # R + v
def rsbi(v):           return _alu(3, v)                                   # v - R
def qaddi(a, v, x=0):  return {**ra(a, x), **_alu(0, v, 1)}                # a word + v
def qmadd(a, m=M17):   return {**ra(a), **_alu(1, m, 1)}                   # a word + (R & m)
def vsadd(l):          return {**_alu(1, M17, 2), "xsh": l + 4}            # lane l's [39:24] + R
def bic(a, v=0):       return {**ra(a), **_alu(2, v, 1)}                   # (R & ~a word) + v


def lea(k, a, x=0):    return {"xop": E["X"]["SETXI"], "xarg": k, **ra(a, x)}
def setx1():           return {"xop": E["X"]["SETX"], "xarg": 1}           # X1 = the matrix read's selector
def setx2():           return {"xop": E["X"]["SETX"], "xarg": 2}           # X2 = R's stack level: 400 + 16 (R & 31), R two words back


def cond_(c, bit):
    f = {"cond": isa.NCOND[c] if c in isa.NCOND else E["C"][c]}
    if bit is not None:
        f["xarg"] = bit << 2 if c == "SEL" else bit
    return f


def jc(c, t, bit=None):   return {"nx": E["NX"]["JC"], "tgt": t, **cond_(c, bit)}
def jnc(c, t, bit=None):  return {"nx": E["NX"]["JNC"], "tgt": t, **cond_(c, bit)}
def out(n, x=None):       return {"out": E["O"][n], **({} if x is None else {"xsh": x})}
def sm(n):                return out("KEY", isa.SM.index(n))
def pok():                return {"pok": 1}      # a parameter it reads was written before the command's last one


# lane steps: a load (LD) or an addition of row * factor in every lane. Rows: 0-3 the clip matrix, 8-11 the position matrix,
# 16-19 the parameters (4x3 and 3x3: a row of three; their fourth column row 27), 24-27 words 060-06F (lane c: word 4 r + c)
ROW0, ROW8, ROW16, ROW24 = "LD", "VLD", "VLDT", "ADD"
ROWS = {ROW0: 0, ROW8: 8, ROW16: 16, ROW24: 24}
_row = 0


def step(k, a, x=0, lanes=(0,), row=None):
    """k: ROW0..ROW24 (load that row's products), "NEXT" (load the next row's), "+" (add the next row's); lanes: those of a
    scratch row whose sums are read (the checker's; row: its number where the text's order is not the program's)"""
    global _row
    _row = ROWS[k] if k in ROWS else _row + 1
    assert row in (None, _row) or k in ("NEXT", "+"), "a step's row"
    _row = _row if row is None else row
    lr = [(CLIP + 4 * _row, CLIP + 4 * _row + 4)] if _row < 4 else [(T + 4 * (_row - 24) + c, T + 4 * (_row - 24) + c + 1) for c in lanes] if _row >= 24 else []
    return {"acc": E["ACC"][{"NEXT": "VLDN", "+": "VADD"}.get(k, k)], **rb(a, x), "lr": tuple(lr)}
def mb3(k, c):         return {"acc": E["ACC"][k], "mb": 1, "lr": ((CURV + c, CURV + c + 1) if c < 3 else (0, 0),)}


def vstep():           return {"acc": E["ACC"]["SUB"], "mb": 1, "lr": ((0, 0),)}      # CM3: the vector matrix's chain, a VEC_TEST's fields


PAIR = out("PUSHH")

# ---------------------------------------------------------------- dispatch, reset
L("NOENT")
I(jc("MREQ", "MMIO"))
I(disp("NOENT"))
L("D1")
I(disp("NOENT"))

L("RESET")
I(li(0), lea(1, 0))
I(lci(0))
for _ in range(4):
    I(call("RCLR"))                    # 64 x 8 words
I(li(0x1000), lea(1, 0))
I(lci(6))
L("RSTI")                              # the identity in the six matrices
for k in (5, 5, 5):
    I(w(0, 1), lea(1, k, 1))
I(w(0, 1), lea(1, 1, 1), djnz("RSTI"))
for k in range(3):
    I(li(0xFFF), w(CURCOL + k))
if CM3:
    I(li(0x100), w(SHIN + 127))        # the shininess table holds the words themselves
for k in range(4):
    I(li(G + 16 * k), w(SLOT + k))
# row 27: a 4x3 parameter's fourth column; row 24, lane 0: 2**16 for the constants below: a pass takes K to 16 K
I(li(0x1000), w(T + 15))
I(li(1 << 16), w(T))
I(li(1 << 16), w(K16))
I(li(1 << 14), w(K16 + 1))
I(li(1 << 8), w(K8))
I(li(1), w(K1))
I(li(1 << 9), w(K9))
I(li(1 << 10), w(K10))
I(li(0xF000), w(KF), lea(1, 0))
I(lci(4))
I(*((li((13677 if F230_MUT != "k" else 13678) if F230 else 3413 if FILL_MUT != "k" else 3414), w(K56)) if FILL else ()))      # (in the clock the loop waits: a reset as long as before)
scope("KL", x1=(0, 9))
L("KL")
I(step(ROW24, KT, 1))
I(step(ROW24, KT + 1, 1))
I()
I(vx(0), w(KT + 2, 1))
I(vx(0), w(KT + 3, 1), lea(1, 2, 1))
I(djnz("KL"))
scope(None)
I(call("SPRE"))
I(li(0x100FF), call("SRETAG"))
I(li(0), sm("SOD"))
I(dirty(1), jmp("NOENT"))
L("RCLR")
for k in range(7):
    I(w(k, 1))
I(w(7, 1), lea(1, 8, 1), djnz("RCLR"))
I(ret())

# ---------------------------------------------------------------- matrix mode, stacks, loads
L("MODE")
I(andi(3), w(MMODE), jmp("D1"))

L("PUSH")
I(cp(PSP), jc("MB1", "PUSH2"))
I(jnc("MB0", "PJSAVE"))
L("PUSHP")
I(addi(1), setx2())
I(andi(63), w(PSP), jmp("CPYS"))
L("PUSH2")
I(jnc("MB0", "PUSHP"))
L("TXSAVE")
I(lea(1, TEX))
I(lea(2, TEXST), call("COPY16"))
I(disp("NOENT"))
L("PJSAVE")
I(lea(1, PROJ))
I(lea(2, PROJST), call("COPY16"))
I(disp("NOENT"))

L("STORE")
I(jc("MB1", "STORE2"))
I(setx2(), jnc("MB0", "PJSAVE"))
L("CPYS")                              # position and vector matrix to the stacks at X2


def copies(src, a, b, last, *f):
    for k in range(16):
        I(cp(a + src[k], f[0]), w(b + k, f[1]), *f[2:], *(last if k == 15 else ()))


scope("CPYS", x2=(0x400, 0x5F1))
for k in range(16):
    I(cp(POS + k), rb(VEC + k), w(k, 2), PAIR, *([jmp("D1")] if k == 15 else []))
scope(None)
L("STORE2")
I(setx2(), jnc("MB0", "CPYS"))
I(jmp("TXSAVE"))

L("POP")
I(rsbi(0), jc("MB1", "POP2"))
I(qmadd(PSP), jnc("MB0", "PJLOAD"))
L("POPP")
I(andi(63), w(PSP))
I(setx2(), jmp("CPYR"))
L("POP2")
I(qmadd(PSP), jnc("MB0", "POPP"))
L("TXLOAD")
I(lea(1, TEXST))
I(lea(2, TEX), call("COPY16"))
I(disp("NOENT"))
L("PJLOAD")
I(lea(1, PROJST))
I(lea(2, PROJ), call("COPY16"))
I(disp("NOENT"), dirty(1))

L("RESTORE")
I(jc("MB1", "RESTORE2"))
I(setx2(), jnc("MB0", "PJLOAD"))
L("CPYR")
scope("CPYR", x2=(0x400, 0x5F1))
for k in range(16):
    I(cp(k, 2), rb(0x200 + k, 2), w(POS + k), PAIR, *([dirty(1), jmp("D1")] if k == 15 else []))
scope(None)
L("RESTORE2")
I(setx2(), jnc("MB0", "CPYR"))
I(jmp("TXLOAD"))

if CM3:
    L("IDENTITY")
    I(jnc("MB0", "ID02"))
    I(lea(1, IDENT), jnc("MB1", "ID1"))
    I(lea(2, TEX), call("COPY16"))
    I(disp("NOENT"))
    L("ID1")
    I(lea(2, POS), call("COPY16"))
    I(cp(PROJ), w(CLIP), jmp("IDCL"))
    L("ID0")
    I(lea(1, IDENT))
    I(lea(2, PROJ), call("COPY16"))
    I(disp("NOENT"), dirty(1))
    L("ID02")                          # (the clip matrix's first word: under a projection's IDENTITY it is made anew anyway)
    I(cp(PROJ), w(CLIP), jnc("MB1", "ID0"))
    scope("CPYI")
    for k in range(16):
        I(cp(IDENT + k), rb(IDENT + k), w(POS + k), PAIR)
    L("IDCL")                          # the clip matrix: the projection
    for k in range(1, 16):
        I(cp(PROJ + k), w(CLIP + k), *([dirty(1 if CM3_MUT == "idd" else 4 if FILL and FILL_MUT != "id" else 0), jmp("D1")] if k == 15 else []))
    scope(None)
for name, src in (("IDENTITY", IDENT), ("LOAD44", PARAM))[1 if CM3 else 0:]:
    L(name)
    I(lea(1, src), jc("MB1", name + "2"))
    I(jnc("MB0", name + "0"))
    I(lea(2, POS), call("COPY16"))
    I(disp("NOENT"), dirty(1))
    L(name + "0")
    I(lea(2, PROJ), call("COPY16"))
    I(disp("NOENT"), dirty(1))
    L(name + "2")
    I(jnc("MB0", "CPYB"))
    I(lea(2, TEX), call("COPY16"))
    I(disp("NOENT"))
L("CPYB")                              # X1's matrix to the position and the vector matrix
scope("CPYB", x1=(IDENT, PARAM + 1))
for k in range(16):
    I(cp(k, 1), rb(k, 1), w(POS + k), PAIR, pok(), *([dirty(1), jmp("D1")] if k == 15 else []))
L("COPY16")                            # X1's 16 words to X2's
scope("COPY16", x1=(PROJ, TEXST + 1), x2=(PROJ, TEXST + 1))
for k in range(16):
    I(cp(k, 1), w(k, 2), pok(), *([ret()] if k == 15 else []))
scope(None)

L("LOAD43")
I(jc("MB1", "LOAD432"))
I(jnc("MB0", "LOAD430"))
I(lea(2, POS), call("LD43"))
I(disp("NOENT"), dirty(1))
L("LOAD430")
I(lea(2, PROJ), call("LD43"))
I(disp("NOENT"), dirty(1))
L("LOAD432")
I(jnc("MB0", "LDB"))
I(lea(2, TEX), call("LD43"))
I(disp("NOENT"))
L("LDB")
scope("LDB")
for k in range(16):
    s = PARAM + 3 * (k >> 2) + (k & 3) if k & 3 != 3 else K12 if k == 15 else KZ
    I(cp(s), rb(s), w(POS + k), PAIR, pok(), *([dirty(1), jmp("D1")] if k == 15 else []))
L("LD43")
scope("LD43", x2=(PROJ, TEX + 1))
for k in range(12):
    I(cp(PARAM + k), w(4 * (k // 3) + k % 3, 2), pok())
I(li(0), w(3, 2))
I(w(7, 2))
I(w(11, 2))
I(li(0x1000), w(15, 2), ret())
scope(None)

# ---------------------------------------------------------------- matrix products on the lanes (ucode.py M32)
XM = dict(x2=(PROJ, TEX + 1))


def lanes44(n, load, b, x, last, mfit=None):
    """R[r][c] = sum over k of row (first + k)'s lane r * word b + 4 k + c; n: 22 words"""
    for t in range(22):
        f = []
        if t < 16:
            f.append(step(load if t % 4 == 0 else "+", b + 4 * (t % 4) + t // 4, x))
        if t >= 6:
            r, c = (t - 6) % 4, (t - 6) // 4
            f += [vx(r), w((CLIP if n == "CLIPUPD" else 0) + 4 * r + c, x)]
        if FILL and n == "CLIPUPD" and t == 20:
            f.append(jc("FILL", "CLIPF"))
        I(*f, *([jnc("MFIT", mfit)] if mfit and t == 0 else []), *(last if t == 21 else ()))
        if mfit and t == 0:
            L(n + "_1")


def rewr(n, *f):
    """the lanes don't hold the parameters (a save state's, or a command between them): written again first"""
    L(n + "R")
    I(call("REWR"))
    I()
    I()
    I(*f, jmp(n + "_1"))


scope("CLIPUPD")
L("CLIPUPD")
lanes44("CLIPUPD", ROW8, PROJ, 0, (dirty(0), ret()))
if FILL:
    L("CLIPF")                         # chain c: row c times 5/6, the other rows times 0; its lane 1 is the column's word c
    for t in range(20):
        c, k = t // 4, t % 4
        f = [vx(3), w(CLIP + 15)] if t == 0 else []
        if t < 16:
            f.append({**step("+" if k else ROW0, K56 if k == c else KZ), **({} if k == c else {"lr": ()})})
        if t >= 7 and (t - 7) % 4 == 0 and (FILL_MUT != "col" or t != 19):
            f += [vx(5 if F230 and F230_MUT != "sh" else 1), w(CLIP + 4 * ((t - 7) // 4) + 1)]
        I(*f, *((dirty(0), ret()) if t == 19 else ()))
scope("VP44", **XM)
L("VP44")                              # (a 4x3's fourth row step reads row 27: gpu3d_gxeng)
lanes44("VP44", ROW16, 0, 2, (ret(),), "VP44R")
rewr("VP44", step(ROW16, 0, 2))
scope("VP33", **XM)
L("VP33")
for t in range(17):
    f = []
    if t < 12:
        f.append(step(ROW16 if t % 3 == 0 else "+", 4 * (t % 3) + t // 3, 2))
    if t >= 5:
        r, c = (t - 5) % 3, (t - 5) // 3
        f += [vx(r), w(4 * r + c, 2)]
    I(*f, *([jnc("MFIT", "VP33R")] if t == 0 else []), *([ret()] if t == 16 else []))
    if t == 0:
        L("VP33_1")
rewr("VP33", step(ROW16, 0, 2))
scope("VSCL", **XM)
L("VSCL")
for t in range(15):
    f = []
    if t < 12:
        f.append(step(ROW16 if t % 3 == 0 else "NEXT", 4 * (t % 3) + t // 3, 2))
    if t >= 3:
        f += [vx(0), w(4 * ((t - 3) % 3) + (t - 3) // 3, 2)]
    I(*f, *([jnc("MFIT", "VSCLR")] if t == 0 else []), *([ret()] if t == 14 else []))
    if t == 0:
        L("VSCL_1")
rewr("VSCL", step(ROW16, 0, 2))
# TRANSLATE: x, y, z in lane 0's rows 16-18 and 1.0 behind them, in the parameter word the command doesn't have
scope("VTRN", **XM)
L("VTRN")
for t in range(19):
    f = [li(0x1000), w(PARAM + 3)] if t == 0 else []
    if t < 16:
        f.append(step(ROW16 if t % 4 == 0 else "+", 4 * (t % 4) + t // 4, 2))
    if t >= 6 and t % 4 == 2:
        f += [vx(0), w(12 + (t - 6) // 4, 2)]
    I(*f, *([jnc("MFIT", "VTRNR")] if t == 0 else []), *([ret()] if t == 18 else []))
    if t == 0:
        L("VTRN_1")
rewr("VTRN", step(ROW16, 0, 2), li(0x1000), w(PARAM + 3))
L("REWR")
for k in range(15, -1, -1):
    I(cp(PARAM + k), w(PARAM + k), *([ret()] if k == 0 else []))
scope(None)


def mprod(name, sub, vec):
    L(name)
    I(jc("MB1", name + "2"))
    I(jnc("MB0", name + "0"))
    I(lea(2, POS), call(sub))
    I(disp("NOENT"), dirty(1))
    L(name + "0")
    I(lea(2, PROJ), call(sub))
    I(disp("NOENT"), dirty(1))
    L(name + "2")
    I(jc("MB0", name + "3"))
    I(lea(2, POS), call(sub))
    if vec:
        I(lea(2, VEC), call(sub))
    I(disp("NOENT"), dirty(1))
    L(name + "3")
    I(lea(2, TEX), call(sub))
    I(disp("NOENT"))


mprod("MUL44", "VP44", True)
mprod("MUL33", "VP33", True)
mprod("SCALE", "VSCL", False)
mprod("TRANS", "VTRN", True)

# ---------------------------------------------------------------- attributes, BEGIN, VIEWPORT, SHININESS
L("PATTRC")
I(par(), w(PATTR), jmp("D1"))
L("PLTT")
I(andi(0x1FFF), w(TEXPAL), jmp("D1"))
L("BEGIN")
I(andi(3), w(PMODE))
I(li(0), w(VNIP))
I(w(NCONS))
I(w(LSREUSE))
L("BEGT0")
I(cp(PATTR), w(CATTR), jmp("D1"))
L("BEGT")
I()
I(jmp("BEGT0"))

if CM2:
    L("VIEWPORT")                      # the parameter itself: gpu3d_gxfin makes its four values of it (VPR)
    I(par(), w(VP), jmp("D1"))
    L("SHIN")                          # the 32 words themselves: gpu3d_gxlight3 keeps four bytes a row (SHW). The table's last word, past
    if CM3:                            # them, says so to the save states (sw/savestate/gxwords.h)
        scope("SHIN")
        for k in range(32):
            I(cp(PARAM + (k ^ 1 if CM3_MUT == "shin" else k)), w(SHIN + k), pok(), *([jmp("D1")] if k == 31 else []))
    else:
        scope("SHIN", x1=(0, 32))
        I(lea(1, 0))
        I(lci(2))
        L("SHL")
        for k in range(16):
            I(cp(PARAM + k, 1), w(SHIN + k, 1), pok())
        I(lea(1, 16, 1), djnz("SHL"))
    scope(None)
    if not CM3:                        # (CM3: that word is written once, at the reset)
        I(li(0x100), w(SHIN + 127), jmp("D1"))
else:
    L("VIEWPORT")                          # P = x0, y0, x1, y1 (bytes)
    scope("VIEWPORT")
    I(par(), w(T))
    I(andi(0xFF), w(VP))                                       # x0
    I(rsbi(1), w(T + 5))                                       # 1 - x0
    I(step(ROW24, K16))
    I()
    I()
    I(vs(0), step(ROW24, K1))                                  # y0
    I(rsbi(0xC0))
    I(andi(0xFF), w(VP + 1))                                   # 192 - y0
    I(vsadd(0), step(ROW24, K8))                               # y1
    I(addi(-0xBF))
    I(andi(0xFF))                                              # y1 - y0 + 1
    I(rsbi(0), w(VP + 3))
    I(vs(0))                                                   # x1
    I(qmadd(T + 5, 0xFF))
    I(andi(0x1FF), w(VP + 2), jmp("D1"))                       # x1 - x0 + 1
    L("SHIN")                              # 32 words of four bytes
    scope("SHIN", x1=(0, 32), x2=(SHIN, SHIN + 125))
    I(lea(1, 0))
    I(lea(2, SHIN))
    I(lci(32))
    L("SHL")
    I(cp(PARAM, 1), w(T), pok())
    I(andi(0xFF), w(0, 2), lea(1, 1, 1))
    I()
    I(step(ROW24, K16))
    I()
    I(step(ROW24, K8))
    I(vs(0))
    I(andi(0xFF), w(1, 2), step(ROW24, K1))
    I(vs(0))
    I(andi(0xFF), w(2, 2))
    I(vs(0))
    I(andi(0xFF), w(3, 2), lea(2, 4, 2), djnz("SHL"))
    scope(None)
    I(disp("NOENT"))

# ---------------------------------------------------------------- SWAP_BUFFERS, the polygon sort (ucode.py)
L("SWAPC")
I(cp(SWPAR), w(SORTM))
I(par())
I(andi(3), w(SWPAR))
if PSW:
    L("SWAP")
    if PSW_MUT != "bgb":
        # (1: not the VBlank: the finish unit's last records are out and the store's order table is free, !s_draw: the frame on show
        # drawn and this swap pending, so the next VBlank takes it, or the VBlank has taken it and the sort still fits before line 215)
        I(jnc("SWAPGO", "SWAP", 1))
    I(li(0), w(SUM))
    I(call("SPRE"))
    I(cp(SUM))
    I(w(SN))
    I(li(0x100FF), call("SWALK"))
    I(cp(SORTM))
    I()
    I(jnc("R0", "SW3"))
    L("SMAN")
    I(qaddi(SN, -1), sm("RP"), w(SN))
    I()
    I(ps("SYB"), jc("R16", "SW3"))
    I(qaddi(SUM, -1))
    I(jnc("R16", "SMAN"))
    I(sm("SOW"), w(SUM), jmp("SMAN"))
    L("SW3")
    I(jnc("SWAPGO", "SW3", 1 if PSW_MUT == "novb" else 0))
    I(cp(SORTM), out("SWAP"))
    I(li(0), out("NPNV", 0))
    I()                                    # (the clock the wait at SDRAW took here: a swap as long as before)
    I(li(1), sm("SOD"), jmp("D1"))
else:
    L("SWAP")
    I(jnc("SWAPGO", "SWAP"))
    I(cp(SORTM), out("SWAP"))
    I(li(0), out("NPNV", 0), w(SUM))
    I(call("SPRE"))
    I(cp(SUM))
    I(w(SN))                               # the frame's polygons: the manual order counts down from them
    L("SWWAIT")
    I(jc("SDRAW", "SWWAIT"))
    I(li(0x100FF), call("SWALK"))
    I(cp(SORTM))
    I()
    I(jnc("R0", "SW3"))
    L("SMAN")
    I(qaddi(SN, -1), sm("RP"), w(SN))
    I()
    I(ps("SYB"), jc("R16", "SW3"))
    I(qaddi(SUM, -1))
    I(jnc("R16", "SMAN"))
    I(sm("SOW"), w(SUM), jmp("SMAN"))
    L("SW3")
    I(li(1), sm("SOD"), jmp("D1"))

L("SPRE")
I(li(0), w(SK))
I(li(7), w(SO))
L("SPO")
I(lci(0))
L("SPI")
I(cp(SK), sm("RB"))
I(addi(0x100), w(SK))
I(cp(SUM))
I(psadd("SCT"), sm("WCT"), w(SUM), djnz("SPI"))
I(qaddi(SO, -1), w(SO))
I()
I(jnc("R16", "SPO"))
I(ret())
L("SWALK")
I(w(SK))
I(li(7), w(SO))
L("SWO")
I(lci(0))
L("SWB")
I(cp(SK), sm("RB"))
I(addi(-1), sm("WBL"), w(SK))
I(ps("SBL"), sm("RP"))
I()
I(jc("R16", "SWN"))
L("SWE")
I(ps("SYB"), sm("RB"))
I()
I(ps("SCT", -1), sm("SOW"))
I(ps("SNX"), sm("RP"))
I(jnc("SEND", "SWE"))
L("SWN")
I(djnz("SWB"))
I(qaddi(SO, -1), w(SO))
I()
I(jnc("R16", "SWO"))
I(ret())
L("SRETAG")
I(w(SK))
I(li(7), w(SO))
L("SRO")
I(cp(SK), lci(0))
L("SRB")
I(sm("RB"))
I(addi(-1), sm("WBL"), w(SK), djnz("SRB"))
I(qaddi(SO, -1), w(SO))
I()
I(jnc("R16", "SRO"))
I(ret())

# ---------------------------------------------------------------- matrix and register-file reads (NOENT's service)
L("MMIO")
I(jnc("DIRTY", "MM2", 3 if F230 else None))           # (F230R: 3 the read service's, 1 a test's)
I(call("CLIPUPD"))
I(jnc("MREQ", "D1"))
L("MM2")
I({**jc("SEL", "MT", 5), **setx1(), "xarg": 5 << 2 | 1})   # 25 up: the tests' results, or any word for a save state
I(jnc("SEL", "MCL", 4))                                    # 0-15: the clip matrix
I(jc("SEL", "MR24", 3))                                    # 16-24: the vector matrix's nine
I(jc("SEL", "MR20", 2))
I(jnc("SEL", "MR0", 1))
I(jc("SEL", "MR1", 0))
P_.xr = {1: (0, 0x800)}
for n, a in (("MR0", 0x010), ("MR1", 0x011), ("MR2", 0x012), ("MCL", CLIP), ("MT", POSTEST - 25)):
    if n == "MR2":
        L("MR20")
        I(jnc("SEL", "MR1", 1))
        I(jmp("MR2"))
        L("MR24")
        for k in range(3):
            I(jc("SEL", "MT", k))
    L(n)
    I(cp(a, 1), out("MRES"), jmp("MMEND"))
P_.xr = {}
L("MMEND")
I()
I()
I(jmp("NOENT"))

# ---------------------------------------------------------------- a polygon token's job (ucode.py CULJOB, CR5, NOCLIPF, BOUNDS)
L("SUBPR")
I(disp("NOENT"))
L("SUBPC")
I()
I()
I(ps("LN"), w(LN), jc("CLW", "PREJ", 5))                   # (LN first: PVF and SIMP count with it)
I(ps("LA0"), w(LA))
I(ps("LA1"), w(LA + 1))
I(ps("LA2"), w(LA + 2))
I(ps("LA3"), w(LA + 3), jc("CLW", "CULKEPT", 6))           # (the facing: the finish unit takes the cull unit's)
I(ps("CS"), w(CSP), jc("PTRIV", "PREJT" if CM3 else "PREJ"))
I(ps("OCM"), w(OCM), jc("FRUN", "CULW", 0))
L("CULW")                              # the cull unit's verdict is still to come: the tests that need none first
I(li(POOL0), w(POOL), jc("SIMP", "CULWS"))
L("CULWAIT")                           # (no write in the waits: the finish unit starts and writes its key in clocks without one)
I(jc("CLW", "PREJ", 5))
I(jnc("CLW", "CULWAIT", 6))
I(jc("OCMZ", "NOCL"))
I(jc("FRUN", "CR5C", 2))
I(jmp("CR5C"))
L("CULKEPT")
I(ps("CS"), w(CSP), jc("PTRIV", "PREJT" if CM3 else "PREJ"))
I(ps("OCM"), w(OCM), jc("FRUN", "CR5", 0))
L("CR5")
I(li(POOL0), w(POOL), jc("SIMP", "NCOC"))
I(jc("OCMZ", "NOCL"))
I(jc("FRUN", "CR5C", 2))
L("CR5C")
I(jc("CLW", "CR5C", 0))
I(jc("CLW", "PREJ", 1))
I()
I()
L("NOCL")
I(jc("PVF", "POVF"))
I(jc("ZDC", "NCOC"))
I(jmp("NCZ"))
L("CULWS")
I(jc("CLW", "PREJ", 5))
I(jnc("CLW", "CULWS", 6))
L("NCOC")
I(cp(LN), out("OC"), jc("FRUN", "FRW", 0))
L("BOUNDS")
I(cp(T), sm("RB"))
L("BND1")
I(jc("FRUN", "BND2", 1))
L("BND2")
I(ps("SCT", 1), sm("WCT"))
I(sm("COMMIT"), jc("FRUN", "FRB", 1))
I(out("NPNV", 1), ret())
L("FRW")                               # (the waits, off the way: a finish unit that is done costs no clock)
I(jc("FRUN", "FRW", 0))
I(cp(T), sm("RB"), jmp("BND1"))
L("FRB")
I(jc("FRUN", "FRB", 1))
I(out("NPNV", 1), ret())
L("NCZ")                               # DISP_1DOT_DEPTH in force: unless the polygon renders its 1-dot ones, the unit's verdict
I(cp(CATTR))
I()
I(jc("R13", "NCOC"))
L("NCW")
I(jc("FRUN", "NCW", 0))
I(jc("ZDR", "PREJ"))
I(cp(LN), out("OC"), jmp("BOUNDS"))
L("PREJ")
I(li(0x10), out("OC"), jc("FRUN", "PREJ1", 2))
L("PREJ1")
I(li(0), w(LSREUSE), ret())
if CM3:
    L("PREJT")                         # rejected by a plane: the DS's time asks whether it crosses another (gpu3d_gxeng oc_clp)
    I(li(0x11), out("OC"), jc("FRUN", "PREJT1", 2))
    L("PREJT1")
    I(li(0), w(LSREUSE), ret())
L("POVF")
I(out("OVF"), jnc("DSC", "PREJ"))
I(li(0x10), out("OC"), jc("FRUN", "POVC", 2))
L("POVC")
I(out("NPNV", 1), ret())

# ---------------------------------------------------------------- the test commands
if CM3:
    L("POSTC")                         # CurVertex is in the dispatcher's latch
    scope("POST")
    I(mb3("VLD", 0), jc("DIRTY", "PTD", 1 if F230 else None))
    L("PT1")
    I(mb3("VADD", 1))
    I(mb3("VADD", 2))
    I(mb3("VADD", 3))
    I()
    I()
    for k in range(4):
        I(vx(k), w(POSTEST + k), *([out("TDONE"), jmp("D1")] if k == 3 else []))
    L("PTD")                           # (the first word's chain ends before the update's products begin)
    I()
    I()
    I(call("CLIPUPD"))
    I()
    I(mb3("VLD", 0), jmp("PT1"))
    L("VECTC")                         # y goes to the upper half of x's word (g_tres: under a VEC_TEST the words 0-3 are the halves above 4-7)
    scope("VECT")
    I(vstep(), jc("PSTEP", "VTCP"))    # (PSTEP: gpu3d_gxeng vc_old)
    L("VT1")
    I(mb3("VADD", 1))
    I(mb3("VADD", 2))
    I(mb3("VADD", 3))
    I()
    I()
    I(vx(0), w(VECTEST))
    I(vx(1), w(POSTEST))
    I(vx(2), w(VECTEST + 1), out("TDONE"), jmp("D1"))
    L("VTCP")                          # the matrix's nine words again, for the chain's copy
    for k in range(9):
        I(cp(VEC + 4 * (k // 3) + k % 3), w(VEC + 4 * (k // 3) + k % 3))
    I()
    I()
    I()
    I(vstep(), jmp("VT1"))
    scope(None)
else:
    L("POSTC")                             # 080: x, y; P (081): z
    scope("POST")
    I(par(), w(CURV + 2))
    f = [cp(PARAM), w(CURV), pok(), step(ROW16, K8)]           # (x with y above it: CurVertex's readers take 16 bits)
    I(*f, jnc("MFIT", "POSTR"))
    L("POST_1")
    I()
    I()
    I(vs(0), w(CURV + 1), jnc("DIRTY", "PT1"))                 # y
    I(call("CLIPUPD"))
    I()
    L("PT1")
    I()
    I(mb3("VLD", 0))
    I(mb3("VADD", 1))
    I(mb3("VADD", 2))
    I(mb3("VADD", 3))
    I()
    I()
    for k in range(4):
        I(vx(k), w(POSTEST + k), *([out("TDONE"), jmp("D1")] if k == 3 else []))
    rewr("POST", *f)

    L("VECTC")                             # P: three signed fields of 10 bits, 1.9
    scope("VECT")
    I(par(), w(T))
    I()
    I()
    I(step(ROW24, K30))
    I(step(ROW24, K20, row=24))
    I()
    I(vs(0), w(T), step(ROW24, K10))                           # x << 6
    I(vs(0))
    I(vsmask(0, 0x1FFC0), w(T + 4))                            # y << 6
    I(vs(0))
    I(vsmask(0, 0x1FFC0), w(T + 8))                            # z << 6
    # the three sums, >> 6: x's to lane 1, y's and z's to lane 0 (rows 24 and 25, read for the last time by then)
    if not DSA:
        for c in range(3):
            for k in range(3):
                I(step("+" if k else ROW24, VEC + 4 * k + c), *([vx(0), w(T + 2 - c)] if c and k == 2 else []))
        I()
        I()
        I(vx(0), w(T + 4), step(ROW24, K9, lanes=(0, 1)))      # >> 3 more: >> 9 in all
        I()
    else:
        # (DSA: one lane, so y's, x's and z's in that order to rows 24, 25 and 26. z's first step reads row 24 in the clock y's sum is
        # written to it, the last clock with the old word: lanes=() tells the checker that this is meant)
        for c, n in enumerate((1, 0, 2)):
            for k in range(3):
                I(step("+" if k else ROW24, VEC + 4 * k + n, lanes=() if (c, k) == (2, 0) else (0,)), *([vx(0), w(T + 4 * c - 4)] if c and k == 2 else []))
        I()
        I()
        I(vx(0), w(T + 8), step(ROW24, K9))
        I(step("NEXT", K9, row=25))
    I()


    def sx12(yes, no, *f):
        """R & FFFF, its bits 15:13 set where bit 12 is; f: a lane step two words behind the value's"""
        I()
        I(jnc("R12", no))
        I(bic(KF, 0xF000), *f[:1])
        if f:
            I(andi(0xFFFF), *f[1:], jmp(yes))
            L(no)
            I(andi(0xFFFF), *f)
            L(yes)
        else:
            L(no)


    I(vx(0))
    sx12("VSX", "VSY", step("NEXT", K9, row=26 if DSA else 25), w(T + 4))   # y
    I(vx(0 if DSA else 1))
    sx12("", "VSX0")                                           # x
    I(andi(0xFFFF), w(T))
    I(vx(0))
    I()
    I(jnc("R12", "VSZ"), step(ROW24, K12))
    I(bic(KF, 0xF000), step("+", K28, row=25))
    I(andi(0xFFFF), w(VECTEST + 1))
    I(jmp("VSE"))
    L("VSZ")
    I(andi(0xFFFF), w(VECTEST + 1), step("+", K28, row=25))
    I()
    I()
    L("VSE")
    I(vx(0), w(VECTEST), out("TDONE"), jmp("D1"))              # x | y << 16

L("BOXC")                              # 080: x, y; 081: z, w; P (082): h, d
scope("BOX")
X0, Y0, Z0, X1_, Y1, Z1 = T + 1, T + 2, T + 3, T + 5, T + 6, T + 7
I(step(ROW16, K24), jnc("MFIT", "BOXR"))
L("BOX_1")
I(step("NEXT", K24))
I(step(ROW16, K24))
I(vs(0), w(X0), step("+", K8))                             # x
I(vs(0), w(Z0), step(ROW16, K8))                           # z
I(step("NEXT", K24))
I(vs(0), w(X1_), step("+", K8))                            # x + w
I(vs(0), w(Y0), step(ROW16, K8))                           # y
I(step("+", KZ))
I(vs(0), w(Z1), step("+", K24))                            # z + d
I()
I()
I(vs(0), w(Y1), jnc("DIRTY", "BX1"))                       # y + h
I(call("CLIPUPD"))
I()
L("BX1")
CORN = [(X0, Y0, Z0), (X1_, Y0, Z0), (X1_, Y1, Z0), (X0, Y1, Z0), (X0, Y1, Z1), (X0, Y0, Z1), (X1_, Y0, Z1), (X1_, Y1, Z1)]
bx = {}
for c, xyz in enumerate(CORN):         # a corner in 8 words: its four steps, its position, then its outcode 8 after w
    for k in range(4):
        bx.setdefault(2 + 8 * c + k, []).append(step("+" if k else ROW0, (*xyz, K12)[k]))
        bx.setdefault(2 + 8 * c + 6 + k, []).append({**vx(k), **w(POOL0 + 16 * c + k), **out("VPOS")})
    bx.setdefault(2 + 8 * c + 18, []).append({**ps("VW"), **w(POOL0 + 16 * c + 15)})
    if CM2:                            # (its complement, two clocks behind: no lane step there; all eight in corner 0's words 4 to 11,
        bx.setdefault(2 + 8 * c + 20, []).append({**rsbi(0x3F), **w(POOL0 + 4 + c)})        # which only a vertex with colors has)
for t in range(max(bx) + 1):
    I(*bx.get(t, []))
FACES = [(0, 1, 2, 3), (4, 5, 6, 7), (0, 3, 4, 5), (1, 2, 7, 6), (0, 1, 6, 5), (2, 3, 4, 7)]
if CM2:                                # the planes that all eight corners are outside of
    I(li(0x3F))
    for c in range(7 if CM2_MUT == "corner" else 8):
        I(bic(POOL0 + 4 + c), *([w(T + 10)] if BOXT and c == 7 else []))
    I(addi(-1))
    I()
    I(jnc("R16", "BNO"))
    L("BFCS")
for n, fc in enumerate(() if BOXT else FACES):
    I(li(0x3F))
    for v in fc:
        I(bic(POOL0 + 16 * v + 15))
    I(rsbi(0x3F), w(OCM))
    I(addi(-1))                        # no vertex outside any plane: inside
    for k, v in enumerate(fc):
        I(li(POOL0 + 16 * v), w(LA + k), *([jc("R16", "BYES")] if k == 1 else []))
    I(li(4), w(LN))
    L(f"BXW{n}")
    I(jc("CLW", f"BXW{n}", 2))
    I(jc("CLW", "BYES", 3))
    I(jnc("CLW", "BYES", 1))
if BOXT:
    BC, BV, BA, BI = T + 8, T + 9, T + 10, T + 11      # the cycles so far, a face left something, the planes all of a face are beyond, an inside face's cycles
    scope(None)
    I(li(0), w(BV))
    I(li(9), w(BC))                    # (13 less the three the test's words take in the model, less one: gpu3d_gxfront cy_k)
    for n, fc in enumerate(FACES):
        I(li(38 if BOXT_MUT == "in" else (38, 42, 38, 50, 38, 38)[n]), w(BI))
        I(li(0x3F))
        for k, v in enumerate(fc):
            I(bic(POOL0 + 4 + v), *([w(BA)] if k == 3 else []))       # (their complements)
        I(li(0x3F))
        for v in fc:
            I(bic(POOL0 + 16 * v + 15))
        I(rsbi(0x3F), w(OCM))
        for k, v in enumerate(fc):
            I(li(POOL0 + 16 * v), w(LA + k), *([call("BFACE")] if k == 3 else []))
    I(cp(BC))
    I(qmadd(BC))
    I(qmadd(BV), out("BOX"), jmp("BEND"))
    L("BFACE")
    I(cp(OCM))
    I(bic(BA, -1 & M17))               # no plane cuts it (a jump sees the word before the last)
    I()
    I(jc("R16", "BNOC"))
    I(li(4), w(LN))
    L("BXW")
    I(jc("CLW", "BXW", 2))
    I(cp(LN), jc("CLW", "BADD", 1))
    L("BVIS")
    I(li(1), w(BV))
    I(cp(LN), jmp("BADD"))
    L("BNOC")
    I(qaddi(OCM, -1 & M17))
    I(li(15))
    I(jnc("R16", "BADD"))              # beyond a plane
    I(li(1), w(BV))
    I(cp(BI))
    L("BADD")
    I(qmadd(BC), w(BC), ret())
else:
    I(li(0), out("BOX"), jmp("BEND"))
if CM2:
    L("BNO")                           # (all of them outside one plane: bit 1, the shorter cost)
    if BOXT and BOXT_MUT != "bno":     # (it is all of the cost where no other plane cuts the box)
        I(li(0x3F))
        for c in range(8):
            I(bic(POOL0 + 16 * c + 15))
        I(rsbi(0x3F))
        I(bic(T + 10, -1 & M17))
        I()
        I(jnc("R16", "BFCS"))
    I(li(198 if BOXT else 2), out("BOX"), jmp("BEND"))
if not BOXT:
    L("BYES")
    I(li(1), out("BOX"))
L("BEND")
I(out("TDONE"), jmp("D1"))
rewr("BOX", step(ROW16, K24))
scope(None)

# ---------------------------------------------------------------- the image
HANDLERS = {1: "MODE", 2: "PUSH", 3: "POP", 4: "STORE", 5: "RESTORE", 6: "IDENTITY", 7: "LOAD44", 8: "LOAD43", 9: "MUL44", 10: "MUL44",
            11: "MUL33", 12: "SCALE", 13: "TRANS", 23: "PATTRC", 25: "PLTT", 30: "SHIN", 31: "BEGIN", 33: "SWAPC", 34: "VIEWPORT",
            35: "BOXC", 36: "POSTC", 37: "VECTC", 39: "BEGT"}
P_.entries = tuple(HANDLERS.values())


def tv_h(h):                           # ucode.py TV_H, TV_K
    return ((h & 7 ^ 2) << 3 | (h >> 5 & 1) << 2 | (h >> 3 & 1) << 1 | (h >> 4 & 1)) << 4


TV_K = {"RESET": 0x130, "DPARAM": 0x170, "SUBPR": 0x171, "SUBPC": 0x172}
GROUPS = [[("A", "ra"), ("A", "rax"), ("A", "rb", 0, 4), ("A", "wa", 0, 4)] + [("B", f) for f in ("xl", "md", "uh", "ps", "y", "xsh")],
          [("A", f) for f in ("cond", "nx", "rbx", "tgt", "xarg", "xop")] + [("A", "rb", 4, 7), ("A", "wa", 4, 7)] +
          [("B", f) for f in ("acc", "mb", "out")]]

if __name__ == "__main__":
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
    roots = {**{tv_h(h): l for h, l in HANDLERS.items()}, TV_K["RESET"]: "RESET", TV_K["DPARAM"]: "D1", TV_K["SUBPR"]: "SUBPR", TV_K["SUBPC"]: "SUBPC"}
    P_.assemble()
    ok = {*isa.NCOND.values(), *(E["C"][c] for c in ("MREQ", "SWAPGO", "DIRTY", "SDRAW", "PTRIV", "FRUN", "MFIT", "DSC", "CLW") + (("PSTEP",) if CM3 else ()))} - ({isa.NCOND["FILL"]} if not FILL else set())
    P_.x_defined([P_.resolve(v) for v in roots.values()], P_.resolve("RESET"), ok)
    img = "up3mz7" if F230 else "up3mz6" if BOXT else "up3mz5" if FILL else "up3mz4" if CM3 else "up3mz3" if PSW else "up3mz2" if CM2 else "up3mz" if DSA else "up3my"
    st = P_.emit(os.path.join(root, f"rtl/gpu3d/gpu3d_gxrom_{img}.sv"), 1024, f"gpu3d_gxrom_{img}", roots, (TV_K["SUBPR"],),
                 {h: tv_h(h) for h in HANDLERS}, TV_K, GROUPS, [("A", "we"), ("A", "wx")])
    pads = [it.where for it in P_.at.values() if it.where.endswith("(pad)")]
    with open(os.path.join(root, f"build/geom/ucode_{img}.labels"), "w") as f:
        f.writelines(f"{a} {k}\n" for k, a in sorted(P_.labels.items(), key=lambda x: x[1]))
    print(f"narrow ALU, {img}: {len(P_.at)} words written ({len(pads)} hazard NOPs), {st}")
    if "-v" in sys.argv:
        print("pads:", *pads)
