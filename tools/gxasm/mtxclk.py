#!/usr/bin/env python3
"""mtxclk.py: the engine's clocks for a matrix command with a separate triangle (VTX_10) behind it, again and again, counted without a
simulator of the RTL: the release image's own words (up3mx, `full`) one a clock, beside the front, the collected parameters, the finish unit's
phase 0 and the first write port, each by its rules in gpu3d_gxeng.sv and gpu3d_gxfin.sv. The command timing model lets an entry go at the DS's
cost (GX_DSCOST), so a round takes at least the DS's time; `engine` is the count without it.

  mtxclk.py          both ways, MTF off and on, beside the DS and the simulated clocks of the lists
  mtxclk.py -v CMD   the round clock by clock"""
import contextlib, io, os, sys
os.environ.update(GX_USORT="1", GX_LUNIT="1", GX_VFIN="2", GX_FF="1", GX_PAR="3", GX_MS="1", GX_CM="1", GX_FBS="1", GX_LFU="1",
                  GX_VMM="1", GX_CLU="1", GX_CULU="1", GX_TG3="1", GX_M32="1")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
with contextlib.redirect_stdout(io.StringIO()):
    import ucode as U, isa
P = U.P_; P.assemble()
N = {k: list(v) for k, v in isa.ENUMS.items()}
SLOT = {h: h for h in range(1, 14)}
DIRECT = {h: b for h, b in P.direct(SLOT)[1].items()}


def words(entry, mode, choose=lambda c, x: False):
    """[(writes, next kind, sets dirty, clears dirty, jc FRUN's phase or None)] from an entry to its DISP (the last word)"""
    pc, st, out = P.labels[entry] if isinstance(entry, str) else entry, [], []
    while len(out) < 400:
        f = {k: P.resolve(v) for k, v in P.at[pc].f.items()}
        nx, c, x = N["NX"][f.get("nx", 0)], N["C"][f.get("cond", 15)], f.get("xarg", 0)
        jc = nx in ("JC", "JNC")
        dt = N["X"][f.get("xop", 0)] == "DIRTY"
        out.append((bool(f.get("we")), nx, dt and x & 1, dt and not x & 1, x if jc and c == "FRUN" else None))
        if nx == "DISP": return out
        if nx == "RET":
            if not st: out.append((False, "DISP", 0, 0, None)); return out             # (a job's: SUBPR)
            pc = st.pop(); continue
        if nx == "CALL": st.append(pc + 1); pc = f["tgt"]; continue
        if nx == "JMP": pc = f["tgt"]; continue
        if jc:
            v = {"DSR": lambda: bool(mode >> x & 1), "MFIT": lambda: True, "FRUN": lambda: False}.get(c, lambda: choose(c, x))()
            pc = f["tgt"] if v == (nx == "JC") else pc + 1; continue
        pc += 1
    raise SystemExit("no DISP")


def cmdw(h, mode, mtf): return words(DIRECT.get(h, h) if mtf else h, mode, lambda c, x: c == "CLW" and x == 7 and mode == 2)
JOB = words("SUBPC", 2, lambda c, x: {"CLW": x == 6, "Z": True, "LT": True}.get(c, False))     # (kept, no plane crossed, room in the RAMs)
CLIP = words("CLIPUPD", 2)[:-1]                                                                  # (behind it: jnc MREQ, D1)
if P.at[P.labels["CLIPUPD"]].f.get("nx"): sys.exit("CLIPUPD starts otherwise")


def run(h, mode, npar, cost, mtf, rounds=24, pace=True, trace=None):
    """-> clocks a round. cost: the DS's cycles of the command's last word (its others 1 each, a vertex 4)"""
    ent = ([("p", i == npar - 1, cost if i == npar - 1 else 1) for i in range(npar)] + [("v", i == 2, 4) for i in range(3)]) * rounds
    rel, t = [], 0
    for e in ent: rel.append(t); t += 2 * e[2]                                    # (the model runs an entry when the last one's cost is up)
    if not pace: rel = [0] * len(ent)
    cw_, job = cmdw(h, mode, mtf), JOB
    hd, hc, mbusy, mrun, dirty, crq, mgq = 0, 0, False, False, False, False, False
    pcv, pw, weo, wem, tok = 0, False, False, False, []
    seq, i, what = [(False, "NOENT", 0, 0, None), (False, "DISP", 0, 0, None)], 0, "idle"
    idle = lambda: ([(False, "NOENT", 0, 0, None), (False, "DISP", 0, 0, None)], 0, "idle")
    fin = kw = pend = False; reads = None; kwt = -1; pops = []; vend = []; fb = set()
    thq = False
    for c in range(200 * rounds):
        if hd >= len(ent) and not tok: break
        ev = hd < len(ent) and rel[hd] <= c - 2
        kind, last = ent[hd][:2] if ev else ("-", False)
        w = seq[i]; fpop = pop = tk = False
        v_cup = kind == "v" and dirty
        spc = crq and dirty
        # ---- the finish unit: phase 0 from its jc FRUN on, when no write of the microcode's is under way
        wf = not wem and not pw
        cw = kw and wf
        run0 = w[4] == 0; run1 = w[4] == 1
        go0 = (run0 or pend) and reads is None and not kw and not fin and not weo and not wem
        # ---- the front
        if kind == "p" and not last: fpop = pcv < 2 and not mbusy
        elif kind == "v": fpop = not mbusy and not dirty and hc in (0, 10)
        mgo = kind == "p" and last and (hc == 0 or hc >= 7) and pcv == 0
        kwait = mtf and kw
        pcgo = pcv > 0 and not weo and not kwait
        creq = kind == "v" and (mtf or dirty) and hc == 0 and (not mbusy or mrun)
        # ---- the microcode's next word
        ni = (seq, i + 1, what)
        if w[1] == "NOENT": ni = ([(False, "NEXT", 0, 0, None), (False, "CALL", 0, 0, None)] + CLIP + [(False, "NEXT", 0, 0, None), (False, "DISP", 0, 0, None)], 0, "clip") if spc else (seq, i + 1, what)
        elif w[1] == "DISP":
            if mgq and kind == "p" and last: pop = True; ni = (cw_, 0, "cmd"); pops.append(c)
            elif tok and tok[0] <= c and not spc and not thq: tk = True; tok.pop(0); ni = (job, 0, "job")
            else: ni = idle()
        elif w[4] == 0 and i > 12 and not fin: ni = (seq, i, what)                 # VPORTF: until the key is written
        if trace is not None and trace <= c < trace + 130:
            print(f"{c:4} {what}{i:<3} {kind}{'*' if last else ' '} pop {int(pop)}{int(fpop)} hc {hc:2} pc {pcv} pw {int(pw)} key {'w' if cw else 'k' if kw else '-'} fin {int(fin)} dirty {int(dirty)} mbusy {int(mbusy)} job {int(tk)}")
        # ---- the clock edge
        thq = ev and (kind == "p" or (dirty or mrun) and kind == "v")
        crq, mgq = creq, mgo and not pop
        if fpop and kind == "v" and last: tok.append(c + 14)                       # its w word in the register file
        if fpop and kind == "v": fb |= {c + 13 + k for k in (0, 1, 3, 6, 7, 10, 15)}   # the finisher's clocks on the store's port B
        if fpop and kind == "v": hc = 1
        elif hc: hc = 0 if hc == 10 else hc + 1
        pcv += int(fpop and kind == "p") - int(pcgo)
        pw = pcgo
        if reads is not None and c not in fb and reads < 3:
            reads += 1
            if reads == 3: kwt = c + 2
        pend = (pend or run0 and i <= 12) and not go0
        if go0 and i <= 14 or go0 and pend: reads = 0
        if cw: kw, fin = False, True
        elif kwt == c + 1: kw, reads = True, None
        elif fin and run0 and i > 12: fin = False
        dirty = True if w[2] else False if w[3] else dirty
        mrun = True if pop else mrun and w[1] != "DISP"
        mbusy = True if pop else mbusy and w[1] != "DISP"
        weo, wem = w[0], weo
        if pop or fpop: hd += 1
        seq, i, what = ni
    a, b = pops[len(pops) // 2], pops[-2]
    return (b - a) / (len(pops) - 2 - len(pops) // 2)


# handler, mode, parameters, the last word's cost, the DS's clocks and the simulated ones (list, `full` without MTF)
LISTS = {"LOAD_4x4": (7, 2, 16, 19, 92, 96), "LOAD_4x3": (8, 2, 12, 19, 84, 91), "projection MULT_4x4": (9, 0, 16, 20, 94, 103),
         "RESTORE": (5, 2, 1, 36, 96, 95), "MULT_4x3": (10, 2, 12, 54, 154, 154), "MULT_3x3": (11, 2, 9, 57, 154, 154)}
if __name__ == "__main__":
    if len(sys.argv) > 2:
        h, m, n, k, *_ = LISTS[sys.argv[2]]; run(h, m, n, k, True, trace=900); sys.exit()
    print(f"{'command + triangle, clocks':28}{'DS':>5}{'sim':>6} | {'count':>6}{'engine':>8} | {'MTF':>6}{'engine':>8}")
    bad = False
    for n, (h, m, np, k, ds, sim) in LISTS.items():
        r = [run(h, m, np, k, mtf, pace=p) for mtf in (False, True) for p in (True, False)]
        print(f"{n:28}{ds:5}{sim:6} | {r[0]:6.1f}{r[1]:8.1f} | {r[2]:6.1f}{r[3]:8.1f}")
        bad |= abs(r[0] - sim) > 1
    sys.exit("the count is off the simulation" if bad else 0)
