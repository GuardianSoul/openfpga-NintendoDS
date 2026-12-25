"""The lighting unit's start behind a stop (gpu3d_gxlight `quiet`): how close to a dispatch (NX = DISP) an image
(luq.py up3mc | up3mfn | up3mx; up3mc by default) writes a word the unit snoops. A DISP in I at clock t writes the register file at t + 2; the front pops a waiting
NORMAL at t + 1 at the earliest, and the unit reads its light mask at that edge and its tables from t + 2 on (a table read
sees writes up to the clock before). So without S_DLY the light mask (CATTR) must not be written in the DISP word or the
one before it, nor any other snooped word in the DISP word itself. Prints every violation; exit 1 if there is one."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
os.environ.update(GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_FF="1", GX_PAR="3", GX_MS="1", GX_CM="1")
im = sys.argv[1] if len(sys.argv) > 1 else "up3mc"
if im not in ("up3mc", "up3mfn", "up3mx"): sys.exit("no such image")
if im != "up3mc": os.environ.update(GX_FBS="1", GX_LFU="1")
if im == "up3mx": os.environ.update(GX_VMM="1", GX_CLU="1", GX_CULU="1", GX_TG3="1", GX_M32="1")
import ucode as u
E, P = u.E, u.P_
P.assemble()
NX = E["NX"]
R = lambda a, n: range(a, a + n)
TAB = set(R(u.VEC, 16)) | {u.USETAB} | set(R(u.MEMI, 3)) | set(R(u.LIGHT, 64)) | set(R(u.SHIN, 128))
xr = getattr(u, "XR", None)
def writes(a):
    f = P.at[a].f
    if not f.get("we"): return None
    return f.get("wa", 0), f.get("wx", 0)
def hit(a, words):
    w = writes(a)
    if w is None: return False
    if w[1]: return True                           # X-relative: reported, to be read by hand
    return w[0] in words
# predecessors by address and by jump target
pred = {}
for a in P.reached:
    f = P.at[a].f; nx = f.get("nx", 0); t = f.get("tgt"); t = P.labels.get(t, t) if t is not None else None
    if nx in (NX["NEXT"], NX["JC"], NX["JNC"], NX["DJNZ"]): pred.setdefault(a + 1, set()).add(a)
    if nx in (NX["JMP"], NX["JC"], NX["JNC"], NX["DJNZ"], NX["CALL"]): pred.setdefault(t, set()).add(a)
rets = [a for a in P.reached if P.at[a].f.get("nx", 0) == NX["RET"]]
for a in P.reached:
    if P.at[a].f.get("nx", 0) == NX["CALL"]: pred.setdefault(a + 1, set()).update(rets)
L = sorted((a, l) for l, a in P.labels.items()); lab = lambda a: [l for b, l in L if b <= a][-1]
n = bad = 0
for a in sorted(P.reached):
    if P.at[a].f.get("nx", 0) != NX["DISP"]: continue
    n += 1
    if hit(a, TAB | {u.CATTR}): bad += 1; print(f"DISP word {a:#x} ({lab(a)}) writes {writes(a)}")
    for p in pred.get(a, ()):
        if writes(p) == (u.CATTR, 0): bad += 1; print(f"the word before DISP {a:#x} ({lab(a)}), {p:#x}, writes CATTR")
print(f"{im}: {n} dispatches reached, {bad} too close")
sys.exit(1 if bad else 0)
