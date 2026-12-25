#!/usr/bin/env python3
"""mfs.py IN.pkl ORIG.vqm OUT.vqm [rounds] [workers] [MEMORY]: don't-care simplification of the plain LUT cells of a post-map
netlist, one cell at a time on the current netlist.
For a cell the care set is: the input combinations that can occur (the cell's fan-in cone a few levels down, cut
nets free) AND for which the cell's output can be seen (a change of the output reaches a register's D input while that
register loads, or any other cell input, within a few levels of fan-out, everything past the window counted as
seen). Outside the care set the function is free, so inputs may drop out, or the cell become a wire or a constant;
cells nobody reads any more go. Each change is made on the netlist as it then stands, so later changes see it.
Every step is logged with the window it used; replay.py proves the result against the input netlist step by step.
MEMORY (a file name, to which the tools' and settings' own hash is added): most cells cannot be changed, and what decides that is all in
their windows. The digests of the windows (digest()) of such cells are kept there, so the next round, the next pass and the next netlist look only at cells
whose window is new. The result is the one without it; a step is proven by replay.py in any case."""
import gc, os, fcntl, hashlib
import sys, pickle, collections, time, os, multiprocessing, copy
LOG = []; MEMO = None
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, BDD, Over, cell_fn, local_tt, emit, DIN, LOUT, CONST, LC
# window: fan-in levels, fan-out levels, cap on fan-in cells, on fan-out cells, on side-input cells; BDD node limit
D_IN, E_OUT, NW, NT, N2, LIM = (int(x) for x in os.environ.get('NETOPT_WINDOW', '3,2,60,12,40,60000').split(','))
NDIV = int(os.environ.get('NETOPT_NDIV', '64'))        # nets tried per cell in a resubstitution
RESUB = os.environ.get('NETOPT_RESUB', '1') == '1'      # NETOPT_RESUB=0: inputs are only dropped, never replaced
RESUB5 = os.environ.get('NETOPT_RESUB5', '0') == '1'   # a variant to measure in a fit: (B) below for five-input cells too
RESUB34 = os.environ.get('NETOPT_NARROW_MORE', '0') == '1'   # and for cells of three and four inputs
# NETOPT_PAIRS=FILE (pairs.py, checked by pairscheck.py): pairs of register outputs that are never 1 together from
# power-up on. A window leaves the states out in which such a pair among its free nets would be 1 together: the cell's
# function is free there. The result is then the same from power-up on, not in every state.
PAIRS = None
if os.environ.get('NETOPT_PAIRS'):
    PAIRS = collections.defaultdict(set)
    for _a, _b in pickle.load(open(os.environ['NETOPT_PAIRS'], 'rb')): PAIRS[_a].add(_b); PAIRS[_b].add(_a)
_LEV = None        # depth of every logic net at the start of the round (the parent sets it before the workers fork)
def window(N, cn, D, E):
    """what the analysis of a cell looks at: (cell, output, input pins, [(net, inverted)], fan-in cells, all cells, fan-out cells, sinks, is the
    output itself seen?, the nets whose readers were asked for), or None for a cell without inputs"""
    c = N.cells[cn]; P = c['ports']; out = P['combout'][0]
    ins = [p for p in DIN if p in P]
    if not ins: return None
    ib = [N.res(P[p][0]) for p in ins]; k = len(ins)
    def cone(nets, depth, cap, into):
        fr = list(nets)
        for lev in range(depth):
            nx = []
            for b in fr:
                d = N.drv.get(b)
                if d is None or d[0] in into or d[0] == cn: continue
                if len(into) >= cap: return
                into.add(d[0])
                for p, ss in N.cells[d[0]]['ports'].items():
                    if p not in LOUT: nx.append(N.res(ss[0])[0])
            fr = nx
    EXP = set(); cone([b for b, _ in ib], D, NW, EXP)
    # fan-out window: T cells between the output and the sinks
    T = []; Tset = set(); sinks = []; hard_root = False; asked = []
    if E > 0:
        level = [out]; seen = set()
        for lev in range(E + 1):
            nx = []
            for net in level:
                if net in seen: continue
                seen.add(net); asked.append(net)
                rs = sorted(N.rd.get(net, ()))
                hard = net in N.asink or lev == E or any(not ((r[0] in N.lc and (r[1] in DIN or r[1] in ('cin', 'sharein'))) or
                                                              (N.cells[r[0]]['type'] == 'dffeas' and r[1] == 'd')) for r in rs)
                if hard:
                    sinks.append(('net', net))
                    if net == out: hard_root = True
                    continue
                for r in rs:
                    if r[0] in N.lc:
                        if r[0] not in Tset:
                            Tset.add(r[0]); T.append(r[0])
                            for o in LOUT:
                                if o in N.cells[r[0]]['ports']: nx.append(N.cells[r[0]]['ports'][o][0])
                    else: sinks.append(('reg', r[0]))
            level = nx
            if len(T) > NT: hard_root = True; break
    else: hard_root = True
    if not hard_root:
        side = []
        for t in T:
            for p, ss in N.cells[t]['ports'].items():
                if p not in LOUT: side.append(N.res(ss[0])[0])
        for kind, r in sinks:
            if kind == 'reg':
                for p in ('ena', 'sclr', 'sload'):
                    if p in N.cells[r]['ports']: side.append(N.res(N.cells[r]['ports'][p][0])[0])
        EXP2 = set(EXP); cone(side, 2, len(EXP) + N2, EXP2); EXP2 |= Tset
    else: EXP2 = EXP
    return c, out, ins, ib, EXP, EXP2, T, sinks, hard_root, asked
def digest(N, cn):
    """all that try_cell reads for a cell, as one number: the cells of each window it may take, with their ports and tables, who reads the nets whose
    readers it asks for, and which nets are no deeper than the cell's deepest input. Where it is the same, so is the result"""
    h = []
    for D, E, lim in TRY:
        w = window(N, cn, D, E)
        if w is None: return None
        c, out, ins, ib, EXP, EXP2, T, sinks, hard, asked = w
        cells = EXP2 | set(T) | {cn} | {r for kind, r in sinks if kind == 'reg'} | {N.drv[b][0] for b, _ in ib if b in N.drv}
        h.append('%s %d %d %d' % (cn, D, E, hard)); h += [x[0] + x[1] for x in sinks]; nets = set()
        for x in sorted(cells):
            q = N.cells[x]; f = q['params']; reg = x not in N.lc; h.append(x + (' in' if x in EXP else '') + (' win' if x in EXP2 else '') + ('' if reg else ' %s %s %s' % (f.get('lut_mask'), f.get('extended_lut'), f.get('shared_arith'))))
            for y, ss in q['ports'].items():
                if reg and y not in ('d', 'ena', 'sclr', 'sload'): continue
                if y in LOUT: h.append(y + ss[0]); nets.add(ss[0]); continue
                b, i = N.res(ss[0]); h.append('%s%d%s' % (y, i, b)); nets.add(b)
        for b in sorted(set(asked) | {b for b, _ in ib}): h.append('%s %d %s' % (b, b in N.asink, sorted(N.rd.get(b, ()))))
        lmax = max((_LEV.get(b, 0) if b in N.drv else 0) for b, _ in ib) if _LEV is not None else 0
        for b in sorted(nets):
            d = N.drv.get(b); h.append('%s %s %s' % (b, d, _LEV is not None and _LEV.get(b) is not None and _LEV[b] <= lmax))
            if PAIRS is not None and b in PAIRS: h.append(str(sorted(PAIRS[b])))
    return hashlib.blake2b('\n'.join(h).encode(), digest_size=16).digest()
def analyze(N, cn, D=D_IN, E=E_OUT, limit=LIM):
    w = window(N, cn, D, E)
    if w is None: return None
    c, out, ins, ib, EXP, EXP2, T, sinks, hard_root, _ = w; P = c['ports']; k = len(ins)
    analyze.win = (0 if hard_root else E, EXP2)
    B = BDD(limit); vid = {}; fn = {}; analyze.bdd = B
    Z = B.var(0); vid['__Z__'] = 0
    def base(b0):
        if b0 in fn: return fn[b0]
        st = [b0]
        while st:
            b = st[-1]
            if b in fn: st.pop(); continue
            if b in CONST: fn[b] = CONST[b]; st.pop(); continue
            if b == out: fn[b] = Z; st.pop(); continue
            d = N.drv.get(b)
            if d is None or d[0] not in EXP2:
                vid[b] = len(vid); fn[b] = B.var(vid[b]); st.pop(); continue
            cc = N.cells[d[0]]; need = []
            for p, ss in cc['ports'].items():
                if p in LOUT: continue
                bb = N.res(ss[0])[0]
                if bb not in fn: need.append(bb)
            if need: st.extend(need); continue
            def I(p):
                if p not in cc['ports']: return None
                bb, ii = N.res(cc['ports'][p][0]); f = fn[bb]
                return B.NOT(f) if ii else f
            for o, f in cell_fn(B, cc, I).items(): fn[cc['ports'][o][0]] = f
            st.pop()
        return fn[b0]
    def sg(s):
        b, i = N.res(s); f = base(b)
        return B.NOT(f) if i else f
    def cof(f, v):
        if f <= 1 or B.n[f][0] != 0: return f
        return B.n[f][2] if v else B.n[f][1]
    Xs = []
    for b, i in ib:
        f = base(b); Xs.append(B.NOT(f) if i else f)
    if hard_root: obs = 1
    else:
        obs = 0
        for kind, r in sinks:
            if kind == 'net':
                f = base(r); cond = 1
            else:
                RP = N.cells[r]['ports']; f = sg(RP['d'][0]); cond = 1
                if 'ena' in RP: cond = B.AND(cond, sg(RP['ena'][0]))
                if 'sclr' in RP: cond = B.AND(cond, B.NOT(sg(RP['sclr'][0])))
                if 'sload' in RP: cond = B.AND(cond, B.NOT(sg(RP['sload'][0])))
            obs = B.OR(obs, B.AND(cond, B.XOR(cof(f, 0), cof(f, 1))))
            if obs == 1: break
    if PAIRS is not None and obs != 0:
        for a_ in [b for b in vid if b in PAIRS]:
            for b_ in PAIRS[a_]:
                if a_ < b_ and b_ in vid: obs = B.AND(obs, B.NOT(B.AND(B.var(vid[a_]), B.var(vid[b_]))))
    def resub():
        """the cell re-expressed with one existing net of the window in place of (A) a fanin whose driver then goes, or
        (B) two fanins of a six-input cell (NETOPT_RESUB5=1: of a five-input cell too). The new net was no deeper at the start of the round than the cell's
        deepest input, so no path grows and no loop can form."""
        if not RESUB or _LEV is None or k < 2 or c['params'].get('extended_lut') == 'on': return None
        F = cell_fn(B, c, lambda p: Xs[ins.index(p)] if p in P else None)['combout']
        on0 = B.AND(obs, F); off0 = B.AND(obs, B.NOT(F))
        if on0 == 0 or off0 == 0: return None
        lmax = max((_LEV.get(b, 0) if b in N.drv else 0) for b, _ in ib); have = set(b for b, _ in ib)
        near = set()
        for b, _ in ib:
            d = N.drv.get(b)
            if d is not None:
                for p, ss in N.cells[d[0]]['ports'].items():
                    if p not in LOUT: near.add(N.res(ss[0])[0])
        divs = []
        for b, f in fn.items():
            if b in CONST or b == out or b in have or f <= 1 or B.n[f][0] == 0: continue
            d = N.drv.get(b)
            if d is not None and (d[1] in ('cout', 'shareout') or _LEV.get(b) is None or _LEV[b] > lmax): continue
            divs.append((b not in near, b, f))
        divs.sort(key=lambda x: (x[0], x[1])); divs = divs[:NDIV]
        def table(Ys):
            tab = {}
            def rec2(i, a_on, a_off, m):
                if a_on == 0 and a_off == 0: return True
                if i == len(Ys):
                    if a_on != 0 and a_off != 0: return False
                    tab[m] = 1 if a_on != 0 else 0; return True
                y = Ys[i]; ny = B.NOT(y)
                return rec2(i + 1, B.AND(a_on, ny), B.AND(a_off, ny), m) and rec2(i + 1, B.AND(a_on, y), B.AND(a_off, y), m | (1 << i))
            return tab if rec2(0, on0, off0, 0) else None
        def sole(j):
            b = ib[j][0]; d = N.drv.get(b)
            return d is not None and len(N.rd.get(b, ())) == 1 and b not in N.asink and N.pure(d[0])
        for j in range(k):
            if not sole(j): continue
            rest = [t for t in range(k) if t != j]
            for _, b, f in divs:
                tab = table([f] + [Xs[t] for t in rest])
                if tab is not None: return ('resub', [ins[t] for t in rest], b, tab, 'a fanin replaced, its cell goes')
        if k == 6 or (RESUB5 and k == 5) or (RESUB34 and k in (3, 4)):
            for j1 in range(k):
                for j2 in range(j1 + 1, k):
                    rest = [t for t in range(k) if t not in (j1, j2)]
                    for _, b, f in divs:
                        tab = table([f] + [Xs[t] for t in rest])
                        if tab is not None: return ('resub', [ins[t] for t in rest], b, tab, 'two fanins for one net (%d -> %d)' % (k, k - 1))
        return None
    care = []
    def rec(i, acc, m):
        if acc == 0: return
        if i == k: care.append(m); return
        rec(i + 1, B.AND(acc, B.NOT(Xs[i])), m); rec(i + 1, B.AND(acc, Xs[i]), m | (1 << i))
    rec(0, obs, 0)
    if len(care) == 1 << k: return resub()
    _, tt = local_tt(c)
    cur = {m: tt[m] for m in care}
    if not cur: return ('const', 0)
    vals = set(cur.values())
    if len(vals) == 1: return ('const', vals.pop())
    keep = list(range(k)); dep0 = [j for j in range(k) if any(tt[m] != tt[m ^ (1 << j)] for m in range(1 << k))]
    def single(j):       # would dropping input j leave its driver unread?
        b = ib[j][0]; d = N.drv.get(b)
        return d is not None and len(N.rd.get(b, ())) == 1 and b not in N.asink and N.pure(d[0])
    changed = True
    while changed:
        changed = False
        for j in sorted(keep, key=lambda j: (not single(j), j)):
            bit = 1 << j; ok = True; nc = {}
            for m, v in cur.items():
                m0 = m & ~bit; w = nc.get(m0)
                if w is None: nc[m0] = v
                elif w != v: ok = False; break
            if ok:
                cur = nc; keep.remove(j); changed = True; break
    if len(keep) == k: return resub()
    if len(keep) == 1:
        j = keep[0]; v0 = cur.get(0); v1 = cur.get(1 << j)
        if v0 is None: v0 = 1 - v1
        if v1 is None: v1 = 1 - v0
        return ('wire', ins[j], v0 == 1)       # inverted when the output is 1 for input 0
    return ('drop', [ins[j] for j in keep], {tuple((m >> j) & 1 for j in keep): v for m, v in cur.items()})
TRY = ((D_IN, E_OUT, LIM), (2, 1, 40000), (1, 0, 20000))
def try_cell(N, cn):
    for D, E, lim in TRY:
        try: return analyze(N, cn, D, E, lim)
        except Over: continue
        finally:
            if analyze.bdd is not None: analyze.bdd.free(); analyze.bdd = None
    return None
def apply(N, cn, r):
    """make the change in N; returns the cells whose surroundings changed"""
    c = N.cells[cn]; P = c['ports']; out = P['combout'][0]; touched = set(); lost = []
    if r[0] == 'const':
        for (rc, rp, ri) in list(N.rd.get(out, ())):
            inv = N.res(N.cells[rc]['ports'][rp][ri])[1]
            N.setin(rc, rp, ri, 'vcc' if (r[1] ^ inv) else 'gnd', False); touched.add(rc)
        lost.append(out)
    elif r[0] == 'wire':
        sb, si = N.res(P[r[1]][0]); si ^= r[2]; rest = False
        for (rc, rp, ri) in list(N.rd.get(out, ())):
            inv = N.res(N.cells[rc]['ports'][rp][ri])[1] ^ si
            if rc in N.lc and rp in DIN or not inv:
                N.setin(rc, rp, ri, sb, inv); touched.add(rc)
            else: rest = True
        if rest or out in N.asink:        # a reader that cannot take the other polarity keeps the cell, as an inverter or buffer
            for p in [p for p in DIN if p in P and p != r[1]]: lost.append(N.delin(cn, p))
            j = DIN.index(r[1]); m = 0
            for idx in range(64):
                if ((idx >> j) & 1) ^ (1 if r[2] else 0): m |= 1 << idx
            if r[1] == 'datag':             # a plain cell has no datag: move the input to dataa
                N.setin(cn, 'datag', 0, *N.res(P['datag'][0])); s = P.pop('datag'); P['dataa'] = s
                N.rd[N.res(s[0])[0]].discard((cn, 'datag', 0)); N.rd[N.res(s[0])[0]].add((cn, 'dataa', 0))
                m = 0x5555555555555555 if r[2] else 0xAAAAAAAAAAAAAAAA
            c['params']['lut_mask'] = '%016X' % m; c['params']['extended_lut'] = 'off'
        else: lost.append(out)
    elif r[0] == 'resub':
        keepp, dnet, table = r[1], r[2], r[3]
        sigs = [dnet] + [P[p][0] for p in keepp]            # the kept inputs keep their signals; the new net comes first
        for p in [p for p in DIN if p in P]: lost.append(N.delin(cn, p))
        for p, sg_ in zip(DIN, sigs):
            P[p] = [sg_]; N.rd[N.res(sg_)[0]].add((cn, p, 0))
        nin = len(sigs); vals = []; last = 0
        for idx in range(1 << nin):                         # a don't-care point takes the value of the care point before it
            v = table.get(idx)
            if v is None: v = last
            else: last = v
            vals.append(v)
        m = 0
        for idx in range(64):
            if vals[idx & ((1 << nin) - 1)]: m |= 1 << idx
        c['params']['lut_mask'] = '%016X' % m; c['params']['extended_lut'] = 'off'
        c['ports'] = {**{p: P[p] for p in DIN if p in P}, **{p: P[p] for p in P if p not in DIN}}
        touched.add(cn)
    else:
        keepp, table = r[1], r[2]
        ext = c['params'].get('extended_lut') == 'on'
        for p in [p for p in DIN if p in P and p not in keepp]: lost.append(N.delin(cn, p))
        if ext:                             # fewer than seven inputs: a plain cell, inputs moved to dataa.. in order
            sig = [P[p] for p in keepp]
            for p in keepp:
                N.rd[N.res(P[p][0])[0]].discard((cn, p, 0)); del P[p]
            newp = list(DIN[:len(keepp)])
            for p, s in zip(newp, sig):
                P[p] = s; N.rd[N.res(s[0])[0]].add((cn, p, 0))
            c['params']['extended_lut'] = 'off'
        else: newp = list(keepp)
        pos = [DIN.index(p) for p in newp]; m = 0
        # a don't-care point takes the value of the nearest care point below it in the table order (any value is right)
        full = {}
        for idx in range(1 << len(newp)):
            key = tuple((idx >> t) & 1 for t in range(len(newp)))
            full[key] = table.get(key)
        last = 0
        for key in sorted(full):
            if full[key] is None: full[key] = last
            else: last = full[key]
        for idx in range(64):
            if full[tuple((idx >> q) & 1 for q in pos)]: m |= 1 << idx
        c['params']['lut_mask'] = '%016X' % m
        # order of ports in the dict: keep data ports first
        c['ports'] = {**{p: P[p] for p in DIN if p in P}, **{p: P[p] for p in P if p not in DIN}}
        touched.add(cn)
    for b in lost:
        d = N.drv.get(b)
        if d: touched.add(d[0])
    N.sweep(lost)
    return touched
_N = None; _KNOWN = set()          # digests of cells nothing could be done about
analyze.bdd = None; analyze.win = None
def _init():
    from nl import memcap
    memcap(float(os.environ.get('NETOPT_WORKER_GB', '3')))
def _work(names):
    out = []
    for i, n in enumerate(names):
        if n in _N.cells:
            g = digest(_N, n) if MEMO else None
            if g is not None and g in _KNOWN: out.append((n, None, None)); continue
            out.append((n, try_cell(_N, n), g))
        if i % 200 == 199: gc.collect()
    return out
def memory(new=None):
    """the digests in the file MEMO; with new, these too are in it from then on"""
    if not MEMO: return set()
    with open(MEMO + '.lock', 'w') as l:
        fcntl.flock(l, fcntl.LOCK_EX); d = open(MEMO, 'rb').read() if os.path.exists(MEMO) else b''; old = {d[i:i + 16] for i in range(0, len(d) - 15, 16)}
        if new is not None and new - old:
            t = '%s.%d' % (MEMO, os.getpid()); open(t, 'wb').write(d[:len(d) // 16 * 16] + b''.join(sorted(new - old))); os.replace(t, MEMO)
    return old
if __name__ == '__main__':
    pkl, fin, fout = sys.argv[1:4]
    rounds = int(sys.argv[4]) if len(sys.argv) > 4 else 2; workers = int(sys.argv[5]) if len(sys.argv) > 5 else 6
    # MEMO FILE: what was found not to change, by digest, in this and in earlier runs with these tools and settings
    if len(sys.argv) > 6 and sys.argv[6]:
        here = os.path.dirname(os.path.abspath(__file__)); MEMO = '%s-%s' % (sys.argv[6], hashlib.sha256(b''.join(open(os.path.join(here, f), 'rb').read() for f in ('mfs.py', 'nl.py')) + repr((TRY, NDIV, RESUB, RESUB5, RESUB34)).encode()).hexdigest()[:16])
    N = NL(pkl); t0 = time.time(); n0 = len(N.lc); tot = collections.Counter(); _KNOWN = memory(); learnt = set()
    for rnd in range(rounds):
        dp = N.depth()
        targets = sorted([n for n in N.lc if N.pure(n)], key=lambda n: -dp[N.cells[n]['ports']['combout'][0]])
        _N = N; _LEV = dp
        chunks = [targets[i::workers * 8] for i in range(workers * 8)]
        with multiprocessing.get_context("fork").Pool(workers, initializer=_init) as pool: res = pool.map(_work, chunks)
        cand = {n: r for ch in res for n, r, g in ch if r is not None}; seen = sum(g is None and r is None for ch in res for n, r, g in ch) if MEMO else 0
        new = {g for ch in res for n, r, g in ch if r is None and g is not None}; learnt |= new; _KNOWN |= new
        print('round %d: %d plain LUT cells, %d of them known not to change, %d candidates, %.0fs' % (rnd, len(targets), seen, len(cand), time.time() - t0)); sys.stdout.flush()
        st = collections.Counter(); before = len(N.lc)
        for n in targets:
            if n not in cand or n not in N.cells: continue
            r = try_cell(N, n)             # again, on the netlist as it now stands
            if r is None: st['no longer holds'] += 1; continue
            if r[0] == 'const' and any(N.cells[x[0]]['type'] == 'dffeas' for x in N.rd.get(N.cells[n]['ports']['combout'][0], ())):
                st['kept: a constant would reach a register input'] += 1; continue      # quartus_map would then remove that register itself
            k0 = len([p for p in DIN if p in N.cells[n]['ports']])
            watch = set([n]) | set(x[0] for x in N.rd.get(N.cells[n]['ports']['combout'][0], ()))
            snap = {x: (copy.deepcopy(N.cells[x]['ports']), dict(N.cells[x]['params'])) for x in watch}
            win = analyze.win
            apply(N, n, r)
            LOG.append({'cell': n, 'kind': r[0], 'E': win[0], 'exp': sorted(win[1]), 'mods': {x: (copy.deepcopy(N.cells[x]['ports']), dict(N.cells[x]['params']))
                                                             for x in watch if x in N.cells and (N.cells[x]["ports"], N.cells[x]["params"]) != snap[x]}})
            st['resub: ' + r[4] if r[0] == 'resub' else r[0] if r[0] != 'drop' else 'inputs %d -> %d' % (k0, len(r[1]))] += 1
        N.loopcheck()
        print('   applied: %s; logic cells %d -> %d, %.0fs' % (dict(sorted(st.items())), before, len(N.lc), time.time() - t0)); sys.stdout.flush()
        tot.update(st)
        if before == len(N.lc) and not any(k.startswith('inputs') or k.startswith('resub') for k in st): break
    print('final sweep removes (logic cells, unread registers)', N.settle(), '; logic cells', n0, '->', len(N.lc))
    N.loopcheck()
    print(emit(N, pkl, fin, fout))
    pickle.dump((LOG, dict(N.new_alias)), open(fout + '.steps', 'wb'))
    memory(learnt); print('steps logged:', len(LOG))
