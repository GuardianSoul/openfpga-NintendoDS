"""EFIN (ucode.py): between the early start of the finish unit's phase 0 (CULLDOT's jc FRUN) and the wait that takes its end
or the drop (a jc FRUN), the card image (up3mc) must read no register through the ports, start no MAC and no division, push no
record word and write no word phase 0 snoops (FACING is phase 1's). Walks every path from the start; prints each violation; exit 1 if any.
EFIN_PLANT=1 plants a fault (the walk starts at CR5C, the clip's way)."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
os.environ.update(GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_FF="1", GX_PAR="3", GX_MS="1", GX_CM="1")
import ucode as u
E, P = u.E, u.P_
P.assemble()
NX = E["NX"]; FR = E["C"]["FRUN"]
SNOOP = set(range(u.LA, u.LA + 10)) | {u.LN, u.CSP, u.FATTR, u.TRT, u.TRA}
ANY = set(P.at[next(iter(P.reached))].f) if os.environ.get("EFIN_DUMP") else None
L = sorted((a, l) for l, a in P.labels.items()); lab = lambda a: [l for b, l in L if b <= a][-1]
start = P.labels["CR5C" if os.environ.get("EFIN_PLANT") else "CULLD1"]
todo, seen, bad = [start], set(), 0
while todo:
    a = todo.pop()
    if a in seen: continue
    seen.add(a); f = P.at[a].f; nx = f.get("nx", 0)
    if os.environ.get("EFIN_DUMP"): print(hex(a), lab(a), f)
    if nx in (NX["JC"], NX["JNC"]) and f.get("cond") == FR: continue          # the unit's end is waited for here
    why = [k for k in ("ra", "rb", "rax", "rbx", "acc", "div", "dv") if f.get(k)]
    if f.get("xs") == E["XS"]["QA"]: why.append("QA")
    if f.get("ys") == E["YS"]["QB"]: why.append("QB")
    if f.get("we") and (f.get("wx") or f.get("wa", 0) in SNOOP): why.append("write")
    if nx in (NX["RET"], NX["DISP"], NX["CALL"]): why.append("leaves")
    if why: bad += 1; print(f"{a:#x} ({lab(a)}): {why}")
    t = f.get("tgt"); t = P.labels.get(t, t) if t is not None else None
    if nx in (NX["NEXT"], NX["JC"], NX["JNC"], NX["DJNZ"]): todo.append(a + 1)
    if nx in (NX["JMP"], NX["JC"], NX["JNC"], NX["DJNZ"]): todo.append(t)
print(f"{len(seen)} words from {lab(start)}, {bad} violations"); sys.exit(1 if bad else 0)
