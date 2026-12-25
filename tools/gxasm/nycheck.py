#!/usr/bin/env python3
"""nycheck.py: does up3my (narrow.py, NALU) meet what gpu3d_gxeng's TXW and MTF ask of an image?
  TXW: no word reads T or T + 1 before writing it, from any entry, but the finish unit's key behind the job's wait (jc FRUN 0)
  MTF: a) no way through a polygon's job ends (RET) without phase 0 waited for or the kill (jc FRUN 2) sent
       b) a matrix command that writes the clip matrix's sources (position or projection matrix) sets dirty by its DISP word
       c) the clocks of a command with a triangle behind it (mtxclk.py's count on these words)"""
import contextlib, io, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import narrow, isa
P, H = narrow.P_, narrow.HANDLERS
P.assemble()
E = isa.ENUMS; NX = E["NX"]; NC = {v: k for k, v in isa.NCOND.items()}
cname = lambda c: NC.get(c, E["C"][c])
F = lambda a: {k: P.resolve(v) for k, v in P.at[a].f.items() if k != "lr"}
ROOT = {**{f"{h} {l}": P.resolve(l) for h, l in H.items()}, "RESET": P.resolve("RESET"), "DPARAM": P.resolve("D1"), "SUBPR": P.resolve("SUBPR"), "SUBPC": P.resolve("SUBPC")}
MUT = os.environ.get("NYMUT", "")
def step(p, st, f, taken=None):
    """successors [(address, stack, edge)]"""
    nx = NX[f.get("nx", 0)]
    if nx == "DISP": return []
    if nx == "RET": return [(st[-1], st[:-1], "")] if st else []
    if nx == "CALL": return [(f["tgt"], st + (p + 1,), "")]
    if nx == "JMP": return [(f["tgt"], st, "")]
    if nx in ("JC", "JNC", "DJNZ"): return [(p + 1, st, "fall"), (f["tgt"], st, "take")]
    return [(p + 1, st, "")]
bad = 0
# ---- TXW
T, n, keys, ix = narrow.T, 0, set(), {}
for word in (T, T + 1):
    for rn, a in ROOT.items():
        seen, work = set(), [(a, (), False)]
        while work:
            p, st, key = work.pop()
            if (p, st, key) in seen: continue
            seen.add((p, st, key)); f = F(p); it = P.at[p]
            for r in P.effects(it)[0]:
                if r[0] == "RF" and r[1] <= word < r[2]:
                    if r[2] - r[1] > 1: ix.setdefault((it.where, r[1], r[2]), set()).add(rn)
                    elif key and word == T: keys.add(it.where)
                    else: n += 1; print(f"  TXW: {rn} reads {word:#x} at {it.where}")
            if f.get("we") and f.get("wa") == word and not f.get("wx") and MUT != "T": continue
            w0 = NX[f.get("nx", 0)] == "JC" and cname(f["cond"]) == "FRUN" and f.get("xarg", 0) == 0 and f["tgt"] != p + 1      # (the start goes on to the next word)
            for q, s, e in step(p, st, f): work.append((q, s, key or (w0 and e == "fall")))
print(f"TXW: {len(ROOT)} ways in, {n} reads of T, T + 1 before a write; the key read at {sorted(keys)}")
for (w, lo, hi), rn in sorted(ix.items()): print(f"  indexed: {w}, words {lo:#x} to {hi - 1:#x}, from {len(rn)} ways in: {', '.join(sorted(rn)[:4])}")
bad += n
# ---- MTF a: the job's ends
seen, work, ends, rej = set(), [(P.resolve("SUBPC"), (), "none")], {}, 0
while work:
    p, st, s = work.pop()
    if (p, st, s) in seen: continue
    seen.add((p, st, s)); f = F(p)
    nx = NX[f.get("nx", 0)]
    if nx == "JC" and cname(f["cond"]) == "FRUN":
        x = f.get("xarg", 0)
        if x == 0 and f["tgt"] != p + 1: s2 = "waited"
        elif x == 0 and s == "none": s2 = "started"
        elif x == 2 and s != "waited": s2 = "killed" if MUT != "K" else s
        else: s2 = s
    else: s2 = s
    if nx == "RET" and not st: ends.setdefault(s2, set()).add(P.at[p].where); continue
    for q, k, e in step(p, st, f): work.append((q, k, s if (s2 == "waited" and e == "take") else s2))
print("MTF a: a job's ends by what the finish unit was told:", {k: sorted(v) for k, v in ends.items()})
bad += len(ends.keys() - {"waited", "killed"})
# ---- MTF b: dirty
def b_check(h, l):
    global bad
    for mode in range(4):
        p, st, wr, dt, k = P.resolve(l), [], set(), False, 0
        while True:
            f = F(p); nx = NX[f.get("nx", 0)]; k += 1
            if f.get("we"):
                key = P.rf_key(f.get("wa", 0), f.get("wx", 0), P.at[p].xr)
                wr |= {n for n, lo in (("PROJ", narrow.PROJ), ("POS", narrow.POS)) if key[1] < lo + 16 and lo < key[2]} if not f.get("wx") else {"X"}
            if E["X"][f.get("xop", 0)] == "DIRTY": dt = bool(f.get("xarg", 0) & 1)
            if E["X"][f.get("xop", 0)] == "SETXI" and f.get("xarg", 0) & 3 == 2 and f.get("ra") in (narrow.PROJ, narrow.POS) and not f.get("rax"): wr.add("PROJ/POS by X2")
            if nx == "DISP" or k > 900: break
            if nx == "RET": p = st.pop(); continue
            if nx == "CALL": st.append(p + 1); p = f["tgt"]; continue
            if nx == "JMP": p = f["tgt"]; continue
            if nx in ("JC", "JNC"):
                c = cname(f["cond"]); v = {"MB0": mode & 1, "MB1": mode >> 1, "MFIT": 1}[c]
                p = f["tgt"] if bool(v) == (nx == "JC") else p + 1; continue
            p += 1
        src = {x for x in wr if x != "X"}
        ok = not src or dt
        out.append((h, l, mode, k, bool(src), dt))
        if not ok and l not in ("PUSH", "STORE"): bad += 1; print(f"  MTF b: {l} in mode {mode} writes {src} without dirty")
out = []
for h, l in H.items():
    if h in range(2, 14): b_check(h, l)
print("MTF b: (command, mode): clip source written / dirty set:", " ".join(f"{l}.{m}:{int(s)}{int(d)}" for h, l, m, k, s, d in out))
# ---- MTF c: clocks
with contextlib.redirect_stdout(io.StringIO()): import mtxclk as M
ref = {n: [M.run(h, m, np, k, t, rounds=160) for t in (False, True)] for n, (h, m, np, k, ds, sim) in M.LISTS.items()}
def words(entry, mode, choose=lambda c, x: None):
    pc, st, o = P.resolve(entry), [], []
    while len(o) < 400:
        f = F(pc); nx = NX[f.get("nx", 0)]; c = cname(f.get("cond", 15)); x = f.get("xarg", 0); jc = nx in ("JC", "JNC"); dt = E["X"][f.get("xop", 0)] == "DIRTY"
        o.append((bool(f.get("we")), nx, bool(dt and x & 1), bool(dt and not x & 1), x if jc and c == "FRUN" else None))
        if nx == "DISP": return o
        if nx == "RET":
            if not st: o.append((False, "DISP", 0, 0, None)); return o
            pc = st.pop(); continue
        if nx == "CALL": st.append(pc + 1); pc = f["tgt"]; continue
        if nx == "JMP": pc = f["tgt"]; continue
        if jc:
            v = {"MB0": mode & 1, "MB1": mode >> 1, "MFIT": 1, "FRUN": 0, "OCMZ": 1, "ZDC": 1, "PVF": 0, "SIMP": 1, "PTRIV": 0, "CLW": x == 6}[c]
            pc = f["tgt"] if bool(v) == (nx == "JC") else pc + 1; continue
        pc += 1
M.cmdw = lambda h, mode, mtf: words(H[h], mode)
M.JOB, M.CLIP = words("SUBPC", 2), None
c, p = [], P.resolve("CLIPUPD")
while True:
    f = F(p); dt = E["X"][f.get("xop", 0)] == "DIRTY"; x = f.get("xarg", 0)
    c.append((bool(f.get("we")), NX[f.get("nx", 0)], bool(dt and x & 1), bool(dt and not x & 1), None))
    if NX[f.get("nx", 0)] == "RET": break
    p += 1
M.CLIP = c
print(f"MTF c: job {len(M.JOB)} words, CLIPUPD {len(c)}\n{'':24}{'DS':>5} | up3mx, MTF off, on | up3my, MTF off, on")
for n_, (h, m, np, k, ds, sim) in M.LISTS.items():
    r = [M.run(h, m, np, k, t, rounds=160) for t in (False, True)] + [M.run(h, m, np, k, True, rounds=160, pace=False)]
    print(f"{n_:24}{ds:5} | {ref[n_][0]:8.1f}{ref[n_][1]:8.1f}   | {r[0]:8.1f}{r[1]:8.1f}  engine alone {r[2]:5.1f}  command {len(words(H[h], m))} words")
sys.exit(bool(bad))
