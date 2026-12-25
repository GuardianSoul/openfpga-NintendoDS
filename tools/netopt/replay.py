#!/usr/bin/env python3
"""replay.py OLD.pkl NEW.pkl STEPS: check a netlist simplification step by step, independently of the pass that made it.
STEPS (written by mfs.py) is only a hint: for each step, which cells get which new inputs and mask, and which window
the pass looked at. This file applies the steps one at a time to its own copy of OLD and proves each one:

  A step replaces the function of one net X (the output of a plain LUT cell) by another: the cell with fewer inputs
  and a new mask, or X's readers rewired to a constant or to another signal (checked structurally: nothing else may
  change). With X cut loose as a free variable Z, every net that leaves a window of fan-out around X (anything read by
  a RAM, DSP, MLAB, pin, PLL, register control input or alias, and every net at the window's edge) and the next-state
  function ena ? (sclr ? 0 : sload ? asdata : d) : q of every register fed from the window is a BDD S(Z, cut) over
  the nets a few levels below (free variables). The step is proven when, for every such S,
      (f_old xor f_new) and (S|Z=1 xor S|Z=0) = 0:
  wherever the old and the new function of X differ, no sink can tell.
  Any other kind of step is proven by building every sink before and after and comparing.

A step that cannot be proven fails the check. At the end the copy, with unread logic cells and unread registers
removed, must be NEW cell for cell. PASS is a proof that NEW is sequentially equivalent to OLD (same registers but those nothing reads, same next-state functions and same
inputs to every RAM, DSP, MLAB, pin and PLL, in every state, reachable or not)."""
import sys, pickle, collections, time, os, copy
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, BDD, Over, cell_fn, memcap, DIN, LOUT, OUTS, CONST, LC
memcap(float(os.environ.get('NETOPT_REPLAY_GB', '5')))
t0 = time.time()
N = NL(sys.argv[1]); NEW = NL(sys.argv[2]); steps, new_alias = pickle.load(open(sys.argv[3], 'rb'))
for a, b in new_alias.items():            # inverted aliases the pass introduced: a name for "not b", nothing else
    assert a not in N.alias and a not in N.cells and a not in N.drv
    N.alias[a] = (b, True); N.new_alias[a] = b; N.inv_alias.setdefault(b, a)
REGC = ('d', 'ena', 'sclr', 'sload', 'asdata')
def window(mods, E):
    """cells in E levels of fan-out of the changed cells; the sinks seen from there"""
    cellsW = set(n for n in mods if N.cells[n]['type'] == LC); regs = set(n for n in mods if N.cells[n]['type'] == 'dffeas'); hard = set(); level = set()
    for n in cellsW:
        for o in LOUT:
            if o in N.cells[n]['ports']: level.add(N.cells[n]['ports'][o][0])
    seen = set()
    for lev in range(E + 1):
        nx = set()
        for net in level:
            if net in seen: continue
            seen.add(net)
            if net in N.asink or lev == E: hard.add(net); continue
            for r in N.rd.get(net, ()):
                c = N.cells[r[0]]
                if c['type'] == LC:
                    if r[0] not in cellsW:
                        cellsW.add(r[0])
                    for o in LOUT:
                        if o in c['ports']: nx.add(c['ports'][o][0])
                elif c['type'] == 'dffeas' and r[1] in REGC: regs.add(r[0])
                else: hard.add(net)
        level = nx
    return cellsW, regs, hard
def below(nets, R):
    ins = set(); fr = set(nets)
    for lev in range(R):
        nx = set()
        for b in fr:
            d = N.drv.get(b)
            if d is None or d[0] in ins: continue
            ins.add(d[0])
            for p, ss in N.cells[d[0]]['ports'].items():
                if p not in LOUT: nx.add(N.res(ss[0])[0])
        fr = nx
    return ins
PCHK = []        # (cell, port, index): inputs of non-logic cells a step rewires, other than a register's d/ena/sclr/sload/asdata
def roots(cellsW, regs):
    r = set(N.res(N.cells[n]['ports'][p][i])[0] for n, p, i in PCHK)
    for n in cellsW:
        for p, ss in N.cells[n]['ports'].items():
            if p not in LOUT: r.add(N.res(ss[0])[0])
    for g in regs:
        for p in REGC:
            if p in N.cells[g]['ports']: r.add(N.res(N.cells[g]['ports'][p][0])[0])
    return r
FWD = [True]     # variable order: depth first through the inputs in port order, or in reverse; a proof may need one or the other
def functions(B, vid, EXP, regs, hard, sigs=()):
    fn = {}
    def var(key):
        v = vid.get(key)
        if v is None: v = len(vid); vid[key] = v
        return B.var(v)
    def base(b0):
        st = [b0]
        while st:
            b = st[-1]
            if b in fn: st.pop(); continue
            if b in CONST: fn[b] = CONST[b]; st.pop(); continue
            d = N.drv.get(b)
            if d is None or d[0] not in EXP: fn[b] = var(b); st.pop(); continue
            c = N.cells[d[0]]; need = [N.res(ss[0])[0] for p, ss in c['ports'].items() if p not in LOUT and N.res(ss[0])[0] not in fn]
            if need: st.extend(need[::-1] if FWD[0] else need); continue        # which input's cone gets its variables first
            def I(p):
                if p not in c['ports']: return None
                bb, ii = N.res(c['ports'][p][0]); f = fn[bb]
                return B.NOT(f) if ii else f
            for o, f in cell_fn(B, c, I).items(): fn[c['ports'][o][0]] = f
            st.pop()
        return fn[b0]
    def sg(s):
        b, i = N.res(s); f = base(b)
        return B.NOT(f) if i else f
    out = {}
    for k, b0, inv in sigs: out[('sig', k)] = B.NOT(base(b0)) if inv else base(b0)
    for n, p, i in PCHK: out[('port', n, p, i)] = sg(N.cells[n]['ports'][p][i])
    for h in hard: out[('net', h)] = base(h)
    for g in regs:
        P = N.cells[g]['ports']
        def gp(p, dflt): return sg(P[p][0]) if p in P else dflt
        q = var(P['q'][0])
        out[('reg', g)] = B.ite(gp('ena', 1), B.ite(gp('sclr', 0), 0, B.ite(gp('sload', 0), gp('asdata', 0), gp('d', 0))), q)
    return out
def setcell(n, ports, params):
    c = N.cells[n]; lost = []; outs = OUTS.get(c['type'], ())
    for p, ss in c['ports'].items():
        if p not in outs:
            for i, x in enumerate(ss):
                b = N.res(x)[0]; N.rd[b].discard((n, p, i)); lost.append(b)
    assert all(ports.get(o) == c['ports'].get(o) for o in outs), 'a step may not change what a cell drives: ' + n
    if c['type'] != LC: assert set(ports) == set(c['ports']) and params == c['params'] and all(len(ports[p]) == len(c['ports'][p]) for p in ports), 'only the inputs of a non-logic cell may be rewired: ' + n
    c['ports'] = copy.deepcopy(ports); c['params'] = dict(params)
    for p, ss in c['ports'].items():
        if p not in outs:
            for i, x in enumerate(ss): N.rd[N.res(x)[0]].add((n, p, i))
    return lost
def windowX(X, E):
    """E levels of fan-out of net X: the logic cells in it, the registers fed from it, the nets that leave it"""
    cellsW = set(); regs = set(); hard = set(); level = {X}; seen = set()
    for lev in range(E + 1):
        nx = set()
        for net in level:
            if net in seen: continue
            seen.add(net)
            if net in N.asink or lev == E: hard.add(net); continue
            for r in N.rd.get(net, ()):
                c = N.cells[r[0]]
                if c['type'] == LC:
                    cellsW.add(r[0])
                    for o in LOUT:
                        if o in c['ports']: nx.add(c['ports'][o][0])
                elif c['type'] == 'dffeas' and r[1] in REGC: regs.add(r[0])
                else: hard.add(net)
        level = nx
    return cellsW, regs, hard
def classify(step, mods):
    """('cell', None): only the subject cell changes;  ('subst', (net, inverted)): readers of X rewired to one signal;  None"""
    subj = step['cell']
    if subj not in N.cells or N.cells[subj]['type'] != LC or set(N.cells[subj]['ports']) & set(LOUT) != {'combout'}: return None
    X = N.cells[subj]['ports']['combout'][0]
    if set(mods) == {subj}: return ('cell', None)
    if subj in mods: return None
    y = None
    for n, (np_, nq) in mods.items():
        c = N.cells[n]
        if nq != c['params'] or set(np_) != set(c['ports']): return None
        for p, ss in c['ports'].items():
            if len(np_[p]) != len(ss): return None
            for i, x in enumerate(ss):
                if np_[p][i] == x: continue
                if p in OUTS.get(c['type'], ()): return None
                xb, xi = N.res(x); yb, yi = N.res(np_[p][i])
                if xb != X: return None
                if y is None: y = (yb, yi ^ xi)
                elif y != (yb, yi ^ xi): return None
    return ('subst', y) if y is not None else None
def cof(B, f, v):
    return (B.n[f][2] if v else B.n[f][1]) if f > 1 and B.n[f][0] == 0 else f
# NETOPT_PAIRS=FILE: the pairs of register outputs the pass was given as never 1 together (pairscheck.py proves them
# for the netlist of the run). A step need only hold where no such pair among the free nets is 1 together.
PAIRS = None
if os.environ.get('NETOPT_PAIRS'):
    PAIRS = collections.defaultdict(set)
    for _a, _b in pickle.load(open(os.environ['NETOPT_PAIRS'], 'rb')): PAIRS[_a].add(_b); PAIRS[_b].add(_a)
def never_both(B, vid, D):
    if PAIRS is None: return D
    for a in [k for k in vid if k in PAIRS]:
        for b in PAIRS[a]:
            if a < b and b in vid: D = B.AND(D, B.NOT(B.AND(B.var(vid[a]), B.var(vid[b]))))
    return D
def prove_z(step, mods, kind, E, R, lim):
    subj = step['cell']; X = N.cells[subj]['ports']['combout'][0]
    cellsW, regs, hard = windowX(X, E)
    if R is None: EXP = set(x for x in step.get('exp', ()) if x in N.cells and N.cells[x]['type'] == LC) | cellsW
    else: EXP = below(roots(cellsW | {subj}, regs), R) | cellsW
    EXP.discard(subj)
    B = BDD(lim); vid = {X: 0}; B.var(0)
    try:
        # the subject's own cone first: its nets get the first variables, as in the pass (the order decides the size)
        f_old = functions(B, vid, EXP | {subj}, (), (), [('x', X, False)])[('sig', 'x')]
        if kind[0] == 'cell':
            saved = (copy.deepcopy(N.cells[subj]['ports']), dict(N.cells[subj]['params']))
            setcell(subj, *mods[subj])
            try: f_new = functions(B, vid, EXP | {subj}, (), (), [('x', X, False)])[('sig', 'x')]
            finally: setcell(subj, *saved)
        else:
            f_new = functions(B, vid, EXP, (), (), [('y', kind[1][0], kind[1][1])])[('sig', 'y')]
        if any(f > 1 and B.n[f][0] == 0 for f in (f_old, f_new)): return False      # the new function may not read X itself
        D = B.XOR(f_old, f_new)
        if D == 0: return True
        S = functions(B, vid, EXP, regs, hard)                                   # X is the free variable 0 here
        D = never_both(B, vid, D)
        if D == 0: return True
        return all(B.AND(D, B.XOR(cof(B, f, 1), cof(B, f, 0))) == 0 for f in S.values())
    except Over: return False
    finally: B.free()
def prove_both(step, mods, E, R, lim):
    """any other step: every sink before and after"""
    saved = {n: (copy.deepcopy(N.cells[n]['ports']), dict(N.cells[n]['params'])) for n in mods}
    hint = set(x for x in step.get('exp', ()) if x in N.cells and N.cells[x]['type'] == LC)
    B = BDD(lim); vid = {}; applied = False
    try:
        cellsW, regs, hard = window(mods, E)
        EXP0 = (hint if R is None else below(roots(cellsW, regs), R)) | cellsW
        for n, (p, q) in mods.items(): setcell(n, p, q)
        applied = True
        cellsW2, regs2, hard2 = window(mods, E)
        EXP = EXP0 | (hint if R is None else below(roots(cellsW2, regs2), R)) | cellsW2
        after = functions(B, vid, EXP, regs | regs2, hard | hard2)
        for n, (p, q) in saved.items(): setcell(n, p, q)
        applied = False
        before = functions(B, vid, EXP, regs | regs2, hard | hard2)
        return all(before[k] == after[k] for k in before)
    except Over: return False
    finally:
        if applied:
            for n, (p, q) in saved.items(): setcell(n, p, q)
        B.free()
st = collections.Counter(); failed = []
for si, step in enumerate(steps):
    mods = {n: v for n, v in step['mods'].items()}
    if any(n not in N.cells for n in mods): failed.append((si, step['cell'], 'names a cell that is not there')); break
    PCHK[:] = [(n, p, i) for n, (np_, nq_) in mods.items() if N.cells[n]['type'] != LC for p, ss in np_.items()
               if p not in OUTS.get(N.cells[n]['type'], ()) and not (N.cells[n]['type'] == 'dffeas' and p in REGC)
               for i, x in enumerate(ss) if x != N.cells[n]['ports'][p][i]]
    kind = classify(step, mods); ok = False; Eh = step.get('E', 2)
    if kind is not None:
        X = N.cells[step['cell']]['ports']['combout'][0]; PCHK[:] = []
        for E, R, lim, fwd in ((Eh, None, 300000, True), (Eh, None, 300000, False), (Eh, 3, 600000, True), (Eh, 3, 600000, False), (2, 3, 600000, True),
                               (2, 5, 1500000, True), (2, 5, 1500000, False), (3, 4, 1500000, True), (Eh, None, 6000000, True), (Eh, None, 6000000, False)):
            FWD[0] = fwd
            ok = prove_z(step, mods, kind, E, R, lim)
            if ok: st['steps proven: %s, %s' % ('cell simplified' if kind[0] == 'cell' else 'readers rewired', 'the window the pass named' if R is None else 'a window of %d levels up, %d down' % (E, R))] += 1; break
    else:
        for E, R, lim in ((max(Eh - 1, 0), None, 2000000), (2, 3, 2000000), (3, 4, 3000000)):
            ok = prove_both(step, mods, E, R, lim)
            if ok: st['steps proven by building every sink before and after'] += 1; break
    if not ok: failed.append((si, step['cell'], step['kind'])); break    # nothing after an unproven step can count
    lost = []
    for n, (p, q) in mods.items(): lost += setcell(n, p, q)
    if kind is not None and kind[0] == 'subst' and (N.rd.get(X) or X in N.asink):       # every reader must have moved
        failed.append((si, step['cell'], 'readers of the replaced net remain')); break
    lost.append(N.cells[step['cell']]['ports']['combout'][0] if step['cell'] in N.cells else None)
    N.sweep([b for b in lost if b])
    if si % 200 == 199: print('  %d steps, %.0fs' % (si + 1, time.time() - t0)); sys.stdout.flush()
for k, v in sorted(st.items()): print('  %5d %s' % (v, k))
print('steps: %d, not proven: %d' % (len(steps), len(failed)))
for f in failed[:10]: print('    step %d %s (%s)' % (f[0], f[1][-80:], f[2]))
N.settle(); N.loopcheck()        # unread logic and unread registers go, as in the pass: nothing reads them
same = set(N.cells) == set(NEW.cells) and all(N.cells[n]['ports'] == NEW.cells[n]['ports'] and N.cells[n]['params'] == NEW.cells[n]['params'] for n in N.cells)
# names: every signal NEW's cells use must mean the same net and polarity in the replayed copy, and the plain aliases
# (pins, plain or inverted, and renamed nets) must be the same; an __ALT_INV__ name of a removed net may be gone from NEW
same_alias = all(NEW.res(x) == N.res(x) for c in NEW.cells.values() for ss in c['ports'].values() for x in ss) and \
             {a: v for a, v in N.alias.items() if '__ALT_INV__' not in a} == {a: v for a, v in NEW.alias.items() if '__ALT_INV__' not in a} and \
             all(N.alias.get(a) == v for a, v in NEW.alias.items())
print('the replayed netlist is NEW cell for cell: %s (%d / %d cells); aliases the same: %s' % (same, len(N.cells), len(NEW.cells), same_alias))
if not same:
    d = [n for n in set(N.cells) ^ set(NEW.cells)][:5] + [n for n in N.cells if n in NEW.cells and (N.cells[n]['ports'] != NEW.cells[n]['ports'] or N.cells[n]['params'] != NEW.cells[n]['params'])][:5]
    for n in d: print('    differs:', n[-90:])
ok = not failed and same and same_alias
print('%.0fs RESULT %s' % (time.time() - t0, 'PASS' if ok else 'FAIL'))
sys.exit(0 if ok else 1)
