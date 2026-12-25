#!/usr/bin/env python3
"""texpw.py: does any microcode read T or T + 1 before writing it, on a way from an address the hardware enters? (gpu3d_gxeng TXW:
TEXIMAGE_PARAM's token leaves these two scratch words out of its five.) Behind the word that waits for the finish unit's phase 0
(jc FRUN to itself or to the outcome's end, bit 0) T holds the unit's sort key, written for that job: such a read is the key's, not TEXPARAM's.
Indexed reads can't be decided here: they are listed by base and line, to be gone through by hand (matrix, stack and pair copies, tables)."""
import contextlib, importlib, io, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
B = dict(GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_FF="1", GX_PAR="3", GX_MS="1", GX_CM="1", GX_FBS="1", GX_LFU="1")
F = dict(B, GX_VMM="1", GX_CLU="1", GX_CULU="1", GX_TG3="1", GX_M32="1")
bad = 0
for name, env in (("up3mfn (rel, light)", B), ("up3mx (full)", F)):
    for k in F: os.environ.pop(k, None)
    os.environ.update(env)
    for m in ("ucode", "asm", "isa"): sys.modules.pop(m, None)
    with contextlib.redirect_stdout(io.StringIO()):
        U = importlib.import_module("ucode")
    P, E = U.P_, U.E if hasattr(U, "E") else sys.modules["asm"].E
    P.assemble()
    N, T = E["NX"], U.T
    roots = {f"handler {h}": h for h in range(40) if h in P.at}
    roots.update({k: P.labels[k] for k in ("RESET", "DPARAM", "SUBPC", "SUBPR", "SUBV", "SV1", "NOENT") if k in P.labels})
    if any(v not in P.at for v in roots.values()): sys.exit("a root without a word")
    n, ix, keys = 0, {}, set()
    FR = E['C']['FRUN']
    for word in (T, T + 1):
        for rn, a in roots.items():
            seen, work = set(), [(a, (), False)]
            while work:
                p, st, key = work.pop()
                if (p, st, key) in seen or p not in P.at: continue
                seen.add((p, st, key)); f = {k: P.resolve(v) for k, v in P.at[p].f.items()}
                rd = P.effects(P.at[p])[0]
                for r, x in (("ra", "rax"), ("rb", "rbx")):                # (effects: only fields the word uses)
                    if f.get(x) and any(q[0] == "RF" and q[1:] == P.rf_key(f.get(r, 0), f[x], P.at[p].xr)[1:] and q[1] <= word < q[2] for q in rd):
                        ix.setdefault((f.get(r, 0), P.at[p].where), set()).add(rn)
                for r in rd:
                    if r[0] == "RF" and r[1] == word and r[2] == word + 1 and word == T and key: keys.add(P.at[p].where)
                    elif r[0] == "RF" and r[1] == word and r[2] == word + 1:
                        n += 1; print(f"  {name}: {rn} reads {word:#x} at {p:#x}", P.at[p].where)
                if f.get("we") and f.get("wa") == word and not f.get("wx"): continue
                nx = f.get("nx", 0)
                wait = nx == N["JC"] and f.get("cond") == FR and f.get("xarg", 0) == 0 and f["tgt"] <= p     # (taken: not written yet)
                if nx in (N["NEXT"], N["JC"], N["JNC"], N["DJNZ"]): work.append((p + 1, st, key or wait))
                if nx in (N["JMP"], N["JC"], N["JNC"], N["DJNZ"]): work.append((f["tgt"], st, key))
                if nx == N["CALL"]: work.append((f["tgt"], st + (p + 1,), key))
                if nx == N["DISP"] and "tgt" in f: work.append((f["tgt"], st, key))
                if nx == N["RET"]:
                    if st: work.append((st[-1], st[:-1], key))
    bad |= n > 0
    for (r, w), rn in sorted(ix.items()): print(f"  indexed: base {r:#x} at {w}, from {len(rn)} ways in: {', '.join(sorted(rn)[:4])}")
    print(f"{name}: {len(roots)} ways in, {n} reads of T, T + 1 before a write")
sys.exit(bad)
