#!/usr/bin/env python3
"""clipclk.py: the microcode's own clocks for a polygon job, without a simulator of the RTL (release image up3mfn).

Runs the assembled words from SUBPC to the job's RET on a register file, one word a clock with isa.py's latencies, and checks the clipped
list against sim/gpu3d/gxclip/gen.py's model. The finish unit is taken as idle: its phase 0 done, its rows free, a division 11 clocks after
the start (gpu3d_gxfin FDIV), so the numbers are the microcode's time alone.

  clipclk.py            the DS lists' shapes, clocks by part
  clipclk.py --random N random polygons against the model"""
import collections, contextlib, io, os, random, sys
os.environ.update(GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_LFU="1", GX_FF="1", GX_PAR="3", GX_MS="1", GX_CM="1", GX_FBS="1")
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "../../sim/gpu3d/gxclip")]
with contextlib.redirect_stdout(io.StringIO()):
    import ucode as U
    import isa
import gen
P = U.P_
P.assemble()
AT, E = P.at, {k: {n: i for i, n in enumerate(v)} for k, v in isa.ENUMS.items()}
N = {k: list(v) for k, v in isa.ENUMS.items()}
LAB = sorted((a, l) for l, a in P.labels.items())
M = 0xFFFFFFFF
DIVCLK = 11
s32, s64 = gen.s32, lambda v: (v + (1 << 63)) % (1 << 64) - (1 << 63)


def run(rf, pu, entry="SUBPC", triv=False, limit=20000, trace=None):
    """rf: {address: s32}; pu: {imm index: value}; -> (clocks, rf, out words, [upc])"""
    pc, stack = P.labels[entry], []
    X, LC = [0, 0, 0, 0], 0
    Rh = [0] * 8                                          # Rh[-1]: R after the last word
    Fh = [(0, 0)] * 8                                     # flags likewise: (value, borrow-exact lt)
    Ah = [0] * 8                                          # the accumulator after word i
    wr = []                                               # (visible at, address, value)
    q = 0; dend = 0; asked = -1; out = []; path = []
    for t in range(limit):
        while wr and wr[0][0] <= t:
            _, a, v = wr.pop(0); rf[a] = v
        f = AT[pc].f
        path.append(pc)
        if trace: trace(t, pc, f, X)
        nx, cond = N["NX"][f.get("nx", 0)], N["C"][f.get("cond", 15)]
        qa = rf.get((f.get("ra", 0) + (X[f["rax"]] if f.get("rax") else 0)) & 0x7FF, 0)
        qb = rf.get((f.get("rb", 0) + (X[f["rbx"]] if f.get("rbx") else 0)) & 0x7FF, 0)
        R = Rh[-1]
        imm = s32(isa.imx(f["imm"], f.get("im", 0))) if "imm" in f else 0
        acc = Ah[-3]                                      # a product of word i is there for word i + 3
        xs, ys = N["XS"][f.get("xs", 1)], N["YS"][f.get("ys", 3)]
        if xs == "ACCX":
            sh = N["XSH"][f.get("xsh", 0)]
            if sh == "S31": x = acc >> 31
            else: x = acc >> {"S0": 0, "S9": 9, "S12": 12, "S21": 21, "S32": 32}[sh]
        elif xs == "ATR":
            x = pu.get(imm, 0) if f.get("xsh") == U.asm.PU_XSH else rf.get(U.asm.ATR_ADDR[f["xsh"]], 0) if hasattr(U, "asm") else 0
        else:
            x = {"QA": qa, "R": R, "Q": q, "ZERO": 0, "ZDOT": 0xFFFFFF, "SNX": 0}.get(xs, 0)
        y = {"QB": qb, "R": R, "IMM": imm, "ZERO": 0}[ys]
        if xs == "ATR" and f.get("xsh") == U.asm.PU_XSH: y = 0
        x, y = s32(x), s32(y)
        op = N["AOP"][f.get("aop", E["AOP"]["PASSX"])]
        if op == "ADD": r = x + y + (1 if xs == "ACCX" and N["XSH"][f.get("xsh", 0)] == "S31" and acc < 0 and acc & 0x7FFFFFFF else 0)
        else:
            r = {"SUB": lambda: x - y, "RSUB": lambda: y - x, "AND": lambda: x & y, "OR": lambda: x | y, "XOR": lambda: x ^ y,
                 "SHL": lambda: x << (y & 31), "SHR": lambda: (x & M) >> (y & 31), "SAR": lambda: x >> (y & 31), "PASSX": lambda: x,
                 "SLT": lambda: int(x < y), "BIC": lambda: x & ~y, "SX16": lambda: (x + 0x8000) % 0x10000 - 0x8000}[op]()
        fl = Fh[-1]
        if f.get("fl"): fl = (s32(r), int(x < y))
        r = s32(r)
        ac = Ah[-1]; k = N["ACC"][f.get("acc", 0)]
        if k != "NONE":
            ma = qa if N["MA"][f.get("ma", 0)] == "QA" else R
            mb = {"QB": qb, "R": R, "IMM": imm}[N["MB"][f.get("mb", 0)]]
            pr = s32(ma) * s32(mb)
            ac = s64({"LD": pr, "ADD": ac + pr, "SUB": ac - pr}[k])
        if f.get("div"):
            den = y & M
            q = s32((acc & (1 << 64) - 1) // den) if den else -1
            dend = t + DIVCLK
        if f.get("we"):
            wr.append((t + 3, (f["wa"] + (X[f["wx"]] if f.get("wx") else 0)) & 0x7FF, r))
        if f.get("out"): out.append((N["O"][f["out"]], r))
        xop, xa = N["X"][f.get("xop", 0)], f.get("xarg", 0)
        nX = list(X)
        if xop == "SETX": nX[xa] = Rh[-2] & 0x7FF
        elif xop == "ADDX": nX[xa & 3] = (X[xa & 3] + ((xa >> 2) + 32) % 64 - 32) & 0x7FF
        elif xop == "SETXI": nX[xa] = f["ra"]
        elif xop == "MOVX": nX[xa & 3] = X[xa >> 2]
        elif xop == "LCI": LC = xa
        elif xop == "LCR": LC = Rh[-2] & 63
        n = pc + 1
        if nx in ("JC", "JNC"):
            v, lt = Fh[-2]
            def busy():
                nonlocal asked
                if t >= dend and asked < 0: asked = t; return 1      # the first look asks
                if t < dend: return 1
                return 0
            c = {"Z": lambda: v == 0, "N": lambda: v < 0, "LT": lambda: lt, "BIT": lambda: Rh[-2] >> xa & 1, "FRUN": lambda: 0, "PTRIV": lambda: triv,
                 "AZ": lambda: Ah[-5] == 0, "A63": lambda: Ah[-5] < 0, "NFIT": lambda: Ah[-5] != s32(Ah[-5]), "DSR": lambda: 1, "DBUSY": busy,
                 "TEX3": lambda: 0}[cond]()
            if cond == "DBUSY" and not c: asked = -1
            if bool(c) == (nx == "JC"): n = P.resolve(f["tgt"])
        elif nx == "JMP": n = P.resolve(f["tgt"])
        elif nx == "CALL": stack.append(pc + 1); n = P.resolve(f["tgt"])
        elif nx == "DJNZ":
            LC -= 1
            if LC: n = P.resolve(f["tgt"])
        elif nx == "RET":
            if not stack: return t + 1, rf, out, path, wr
            n = stack.pop()
        elif nx == "DISP": raise SystemExit("DISP in a job")
        X = nX; Rh.append(r); Fh.append(fl); Ah.append(ac); Rh.pop(0); Fh.pop(0); Ah.pop(0); pc = n
    raise SystemExit(f"no end: {[lab(p) for p in path[-6:]]}")


def lab(a): return [l for b, l in LAB if b <= a][-1]


PART = ("cull", "the clip's start and planes", "list walk", "new vertices", "copy back, color fill", "outcome")
def part(a):
    l = lab(a)
    if l.startswith(("HALF", "hs_", "hk_", "hq_")): return PART[2]
    if l.startswith(("SEG", "SGQ", "ad_", "wd_")): return PART[3]
    if l in ("CLDONE", "CLCP", "CLRET", "CMASK", "CML", "CMRET", "COPYV"): return PART[4]
    if l in ("DOCLIP", "NOTRIV", "NTCP", "CLIP", "CR5C", "CR5", "FARCK", "CLFAR", "HFAR") or l.startswith(("cms_", "cps_", "cns_")): return PART[1]
    if a >= P.labels["NOCLIP"] and a < P.labels["COPYV"]: return PART[5]
    return PART[0]


def job(vs, cs=0, cattr=0xC0 | 1 << 12):
    """a polygon of vertices vs ([x y z w r g b s t], groups from 2, a strip's pair in 0 and 1); (clocks, by part, right?)"""
    n = len(vs); gs = [0, 1] + list(range(2, n)) if cs else list(range(2, 2 + n))
    g8 = {g: v for g, v in zip(gs, vs)}
    grp = lambda g: U.grp(g)
    rf = {grp(g) + k: w for g, v in g8.items() for k, w in zip((0, 1, 2, 3, 4, 5, 6, 8, 9), v)}
    rf[U.CATTR] = cattr
    oc = lambda v: sum((v[k] > v[3]) << k | (v[k] < -v[3]) << k + 3 for k in range(3))
    ocm = 0
    for i, v in enumerate(vs):
        ocm |= oc(v)
    pu = {U.PU_LA + k: grp(g) for k, g in enumerate(gs)}
    pu.update({U.PU_LN: n, U.PU_CS: cs, U.PU_OCM: ocm, U.PU_SA: 0, U.PU_NP: 5, U.PU_NVLN: 30, U.PU_NCONS: 0, U.PU_CUR: 0})
    ck, rf2, out, path, wr = run(rf, pu)
    for _, a, v in wr: rf2[a] = v
    c = collections.Counter(part(a) for a in path)
    ok = True
    if ocm and cattr:
        none, ovf, lst, pool, m, made = gen.clip(dict(g8), gs, n, cs, ocm, cattr >> 12 & 1, U.NSLOTGRP)
        clipped = any(lab(a) == "CLIP" for a in path)
        if clipped and not none and not ovf:
            la = [rf2.get(U.LA + k, 0) & 0xFFF for k in range(rf2[U.LN])]
            ok = len(la) == len(lst)
            for i, (a, g) in enumerate(zip(la, lst)):
                w = [rf2.get(a + k, 0) for k in (0, 1, 2, 3, 4, 5, 6, 8, 9)]
                ok &= all((x >> 12 if 4 <= k < 7 else x) == (y >> 12 if 4 <= k < 7 else y) for k, (x, y) in enumerate(zip(w, m[g])))
    return ck, c, ok, path


def V(x, y, z=0, w=0x1000): return [x, y, z, w, 0x1FFFFF, 0xFFFFF, 0x3FFFF, 100, 200]
SHAPES = {"inside": [V(-900, -900), V(900, -900), V(0, 900)],
          "one vertex out at a side": [V(-900, -900), V(5000, -900), V(0, 900)],
          "two vertices out at a side": [V(-900, -900), V(5000, -900), V(5000, 900)],
          "one vertex out at a corner": [V(-900, -900), V(9000, 6000), V(900, 900)],
          "corner, four new vertices": [V(-900, 3500), V(4500, 4500), V(3500, -900)],
          "one vertex out, near": [V(-900, -900), V(900, -900, -5000), V(0, 900)],
          "one vertex out, far": [V(-900, -900), V(900, -900, 5000), V(0, 900)],
          "quad, two out at a side": [V(-900, -900), V(5000, -900), V(5000, 900), V(-900, 900)]}
if __name__ == "__main__":
    if len(sys.argv) > 1:
        R, bad, tot, cut = random.Random(1), 0, 0, 0
        for _ in range(int(sys.argv[2])):
            n = R.choice((3, 3, 4)); vs = []
            for k in range(n):
                w = R.randint(1, 0x8000)
                vs.append([R.randint(-2 * w, 2 * w) if R.random() < .5 else R.randint(-w, w) for _ in range(3)] + [w] + [R.randrange(512) << 12 | 0xFFF for _ in range(3)] + [R.randint(-32768, 32767) for _ in range(2)])
            ck, c, ok, path = job(vs); bad += not ok; tot += 1; cut += any(lab(a) == "NOCLIP" for a in path)
        print(f"{tot} polygons, {cut} of them clipped and drawn, {bad} differ from the model")
    else:
        print(f"{'':30s}{'job':>5} " + " ".join(f"{p[:14]:>15}" for p in PART))
        for k, vs in SHAPES.items():
            ck, c, ok, _ = job(vs)
            print(f"{k:30s}{ck:5d} " + " ".join(f"{c[p]:15d}" for p in PART) + ("" if ok else "  DIFFERS"))
