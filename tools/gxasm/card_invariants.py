"""Control-store facts the card's geometry RTL relies on (the up3m image: GX_PAR 3, MS), checked over the reached
words with a call-stack walk (asm.py's Prog):
  1. every microcode division is waited for (a jc DBUSY loop) before any DISP, jc FRUN or other division, so the
     engine's divider is idle whenever the finish unit's phase 0 runs (gpu3d_gxfu ZSH: Z's numerator is anz itself);
  2. SUBP's only predecessors are taken jc PSTEP words, and SUBPR (the job-ending DISP) is reached only as a return
     (of SUBP's call, or of a polygon token's DISP), so a job's end always follows its start (gpu3d_gxeng SPLIT: the
     frees take je alone).
    python3 tools/gxasm/card_invariants.py"""
import importlib, os, sys
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
os.environ.update(GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_FF="1", GX_PAR="3", GX_MS="1", GX_CM="1")
ucode = importlib.import_module("ucode")
asm = importlib.import_module("asm")
E = asm.E
P = ucode.P_
P.assemble()
N = E["NX"]
ret_sites = [a + 1 for a, it in P.at.items() if it.f.get("nx") == N["CALL"]]


def nexts(b, f, stk):
    nx = f.get("nx", 0)
    out = []
    if nx in (N["NEXT"], N["JC"], N["JNC"], N["DJNZ"]):
        out.append((b + 1, stk))
    if nx in (N["JMP"], N["JC"], N["JNC"], N["DJNZ"]):
        out.append((P.resolve(f["tgt"]), stk))
    if nx == N["CALL"]:
        out.append((P.resolve(f["tgt"]), stk + (b + 1,)))
    if nx == N["RET"]:
        out += [(stk[-1], stk[:-1])] if stk else [(r, ()) for r in ret_sites]
    return [(x, s) for x, s in out if x in P.at]


def waitw(a, f):
    """a jc DBUSY back to a run of plain words ending here: the divider wait (ucode.py waitd)"""
    if f.get("nx") != N["JC"] or f.get("cond") != E["C"]["DBUSY"]:
        return False
    t = P.resolve(f["tgt"])
    return t <= a and all(not P.at[x].f.get("nx") and not P.at[x].f.get("div") for x in range(t, a))


bad = 0
nd = 0
for a in sorted(P.reached):
    f0 = P.at[a].f
    if not f0.get("div"):
        continue
    nd += 1
    seen = set()
    work = nexts(a, f0, ())
    while work:
        b, stk = work.pop()
        if (b, stk) in seen:
            continue
        seen.add((b, stk))
        f = P.at[b].f
        if waitw(b, f):
            continue
        if f.get("div") or f.get("nx") == N["DISP"] or (f.get("nx") in (N["JC"], N["JNC"]) and f.get("cond") == E["C"]["FRUN"]):
            print(f"1: the division at {a:#x} reaches {b:#x} before a DBUSY wait")
            bad += 1
            continue
        work += nexts(b, f, stk)
print(f"1: {nd} reached division words")

SUBP, SUBPR = P.labels["SUBP"], P.labels["SUBPR"]
if P.at[SUBP].f.get("nx") != N["CALL"]:
    print(f"2: SUBP ({SUBP:#x}) is not a call")
    bad += 1
for a in sorted(P.reached):
    f = P.at[a].f
    nx = f.get("nx", 0)
    tg = P.resolve(f["tgt"]) if "tgt" in f else None
    falls = nx in (N["NEXT"], N["JC"], N["JNC"], N["DJNZ"])
    if (tg == SUBP and not (nx == N["JC"] and f.get("cond") == E["C"]["PSTEP"])) or (falls and a + 1 == SUBP):
        print(f"2: {a:#x} reaches SUBP other than by a taken jc PSTEP")
        bad += 1
    if tg == SUBPR or (falls and a + 1 == SUBPR):
        print(f"2: {a:#x} reaches SUBPR other than by a return")
        bad += 1
# 3: the operations gpu3d_gxeng CMX builds no logic for
gone = {E["AOP"][k] for k in ("MAX", "MIN", "SX11", "MABS", "K4", "FSH")}
for a in sorted(P.reached):
    if P.at[a].f.get("aop", 0) in gone:
        print(f"3: {a:#x} uses an operation CMX leaves out")
        bad += 1
print("PASS" if not bad else f"FAIL ({bad})")
sys.exit(1 if bad else 0)
