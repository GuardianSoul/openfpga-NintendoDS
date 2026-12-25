#!/usr/bin/env python3
"""restruct.py IN.pkl IN.vqm OUT.vqm: restructure plain LUT cells without changing the function of any net that stays.
1. Absorb. A plain cell that only plain cells read goes into each of its readers where that is cheaper in sum: the
   cell's own price is saved, and a reader that grows from five inputs or fewer to six costs half an ALM more. No
   reader gets more than six inputs, and none gets deeper.
2. Share. A six-input cell that is g(h(a, b), its four other inputs), or a six- or seven-input cell that is
   g(h(a, b, c), the rest), where two or more such cells have the same h of the same nets: h becomes one new cell and
   each of them drops to five or four inputs. Only where h is ready no later than the cell's latest input, so that
   the cell's own output is no later than before. "Ready" is counted in levels of logic: a register's output at 0, a
   logic cell one level after its latest input, a carry a tenth of a level along its chain, and a block RAM, MLAB or
   DSP output three, two and four levels (they are slow sources, and a path from one must not gain a cell).
3. Reuse. A cell of six inputs (or seven) that is g(h(a, b), the rest) or g(h(a, b, c), the rest) where another plain
   cell already computes that h, or its complement, of exactly those nets: it reads that cell in their place. No new
   cell; the same timing rule.
Prices: a cell of six or seven inputs is a whole ALM, a smaller one half (what an ALM can hold). Two variants exist
to be measured against that in a fit, never as defaults before one: NETOPT_PRICE=est decides by the synthesis
estimate's own weights (seven inputs 1.0, six 0.776, fewer 0.455), which takes more absorb steps; and
NETOPT_REUSE_SMALL=1 lets step 3 narrow cells of four and five inputs too (no price changes there by either rule:
the cell only reads fewer nets).
Nothing here uses a don't-care: every net that is in both netlists is the same function of the same nets, and
seqeq.py proves the result against the input (every register, RAM, DSP and pin input the same function)."""
import sys, os, collections, itertools
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, DIN, LOUT, LC, CONST, local_tt, emit, arrival
N = NL(sys.argv[1]); st = collections.Counter(); kinds = {'absorb': [], 'share': [], 'reuse': []}
ABSORB = os.environ.get('NETOPT_ABSORB', '1') == '1'; SHARE = os.environ.get('NETOPT_SHARE', '1') == '1'
REUSE = os.environ.get('NETOPT_REUSE', '1') == '1'
EST = os.environ.get('NETOPT_PRICE', '') == 'est'; SMALL = os.environ.get('NETOPT_REUSE_SMALL', '0') == '1'
MORE = os.environ.get('NETOPT_NARROW_MORE', '0') == '1'      # step 3 by the wider rule of reuse_more()
def price(k):
    if EST: return 1.0 if k >= 7 else 0.776 if k == 6 else 0.455
    return 1.0 if k >= 6 else 0.5
def cell_tt(n):
    """(input nets, truth table over them, positive) of a plain cell; None when an input repeats or is a constant"""
    c = N.cells[n]; ins, tt = local_tt(c); nets = []; flip = 0
    for i, p in enumerate(ins):
        b, inv = N.res(c['ports'][p][0]); nets.append(b)
        if inv: flip |= 1 << i
    if len(set(nets)) != len(nets) or any(b in CONST for b in nets): return None
    return nets, [tt[a ^ flip] for a in range(len(tt))]
def mask(tt, k):
    m = 0
    for idx in range(64):
        if tt[idx & ((1 << k) - 1)]: m |= 1 << idx
    return '%016X' % m
def setcell(n, nets, tt):
    """cell n becomes the plain function tt of nets, on dataa, datab, ... in order; returns the nets it no longer reads"""
    c = N.cells[n]; P = c['ports']; old = [N.delin(n, p) for p in [p for p in DIN if p in P]]
    for p, b in zip(DIN, nets):
        P[p] = [b]; N.rd[b].add((n, p, 0))
    c['params']['lut_mask'] = mask(tt, len(nets)); c['params']['extended_lut'] = 'off'
    c['ports'] = {**{p: P[p] for p in DIN if p in P}, **{p: P[p] for p in P if p not in DIN}}
    return [b for b in old if b not in nets]
def absorb():
    changed = True
    while changed:
        changed = False
        for h in sorted(N.lc):
            if h not in N.cells or not N.pure(h): continue
            out = N.cells[h]['ports']['combout'][0]
            if out in N.asink: continue
            rs = N.rd.get(out, ())
            if not rs or any(r[0] == h or r[0] not in N.lc or not N.pure(r[0]) or r[1] not in DIN for r in rs): continue
            b = cell_tt(h)
            if b is None: continue
            hn, ht = b; gain = price(len(hn)); plan = []
            for g in sorted(set(r[0] for r in rs)):
                a = cell_tt(g)                                  # None too when the reader has the net on two inputs
                if a is None: plan = None; break
                gn, gt = a
                U = [x for x in gn if x != out] + [x for x in hn if x not in gn]
                if not U or len(U) > 6: plan = None; break
                gain -= price(len(U)) - price(len(gn))
                pos = {x: i for i, x in enumerate(U)}; tt = []
                for v in range(1 << len(U)):
                    hv = ht[sum(((v >> pos[x]) & 1) << i for i, x in enumerate(hn))]
                    tt.append(gt[sum((hv if x == out else (v >> pos[x]) & 1) << i for i, x in enumerate(gn))])
                plan.append((g, U, tt))
            if not plan or gain <= 0: continue
            lost = []
            for g, U, tt in plan: lost += setcell(g, U, tt); kinds['absorb'].append(g)
            N.sweep(lost)
            assert h not in N.cells, h
            st['absorbed: a cell of %d inputs into %s' % (len(hn), 'its reader' if len(plan) == 1 else '%d readers' % min(len(plan), 3)
                                                             + (' or more' if len(plan) >= 3 else ''))] += 1
            st['cells absorbed'] += 1; changed = True
def columns(t, k, S):
    """the cofactors of a k-input table for every value of the inputs S, each over the other inputs in order"""
    rest = [i for i in range(k) if i not in S]; cols = []
    for sv in range(1 << len(S)):
        col = 0
        for rv in range(1 << len(rest)):
            a = 0
            for j, i in enumerate(S): a |= ((sv >> j) & 1) << i
            for j, i in enumerate(rest): a |= ((rv >> j) & 1) << i
            col |= t[a] << rv
        cols.append(col)
    return rest, cols
def share():
    dp = arrival(N); G = collections.defaultdict(list)
    for n in sorted(N.lc):
        if not N.pure(n): continue
        r = cell_tt(n)
        if r is None or len(r[0]) < 6: continue
        nets, t = r; k = len(nets); dmax = max(dp.get(b, 0.0) for b in nets)
        for sz in (2, 3):
            if sz == 2 and k != 6: continue                     # seven inputs to six is no gain
            for S in itertools.combinations(range(k), sz):
                if max(dp.get(nets[i], 0.0) for i in S) + 1.0 > dmax: continue
                rest, cols = columns(t, k, S)
                if len(set(cols)) != 2: continue
                h = [1 if cols[sv] == cols[0] else 0 for sv in range(1 << sz)]          # h is 1 where every input of S is 0
                if any(all(h[sv] == h[sv ^ (1 << j)] for sv in range(1 << sz)) for j in range(sz)): continue    # h ignores an input
                order = sorted(range(sz), key=lambda j: nets[S[j]])
                hk = tuple(h[sum(((sv >> jj) & 1) << order[jj] for jj in range(sz))] for sv in range(1 << sz))
                G[(tuple(nets[S[j]] for j in order), hk)].append(n)
    used = set(); idx = 0
    for key in sorted(G, key=lambda k: (-len(G[k]), k)):
        free = [n for n in G[key] if n not in used]
        if len(free) < 2: continue
        hnets, hk = key
        path = free[0].rsplit('|', 1)[0] if '|' in free[0] else ''
        while True:
            net = (path + '|' if path else '') + 'netopt_h%d' % idx; inst = net + '_I'; idx += 1
            if inst not in N.cells and net not in N.drv and net not in N.alias and not N.rd.get(net): break
        N.cells[inst] = {'type': LC, 'ports': {**{p: [b] for p, b in zip(DIN, hnets)}, 'combout': [net]},
                         'params': {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': mask(list(hk), len(hnets))}}
        N.lc.add(inst); N.drv[net] = (inst, 'combout')
        for p, b in zip(DIN, hnets): N.rd[b].add((inst, p, 0))
        for n in free:
            nets, t = cell_tt(n); k = len(nets); S = tuple(nets.index(b) for b in hnets)
            rest, cols = columns(t, k, S)
            # in the order of hnets, h is 1 exactly where the cell's column is the one of "all of S at 0"
            assert all((cols[sv] == cols[0]) == bool(hk[sv]) for sv in range(1 << len(S))) and len(set(cols)) == 2, n
            one = cols[0]; zero = next(c for c in cols if c != one); tt = []
            for v in range(1 << (len(rest) + 1)):
                col = one if v & 1 else zero
                tt.append((col >> (v >> 1)) & 1)
            setcell(n, [net] + [nets[i] for i in rest], tt); used.add(n); kinds['share'].append(n)
            st['shared: a cell of %d inputs to %d' % (k, len(rest) + 1)] += 1
        st['new cells (%d inputs)' % len(hnets)] += 1; st['cells narrowed'] += len(free)
def sorted_tt(nets, t):
    """the table over the nets in sorted order"""
    order = sorted(range(len(nets)), key=lambda j: nets[j])
    return tuple(nets[j] for j in order), tuple(t[sum(((sv >> jj) & 1) << order[jj] for jj in range(len(nets)))] for sv in range(1 << len(nets)))
def reuse():
    dp = arrival(N); small = collections.defaultdict(list)
    for n in sorted(N.lc):
        if not N.pure(n): continue
        r = cell_tt(n)
        if r is None or not 2 <= len(r[0]) <= (4 if SMALL else 3): continue
        hn, tk = sorted_tt(*r); small[hn].append((n, tk))
    for n in sorted(N.lc):
        if n not in N.cells or not N.pure(n): continue
        r = cell_tt(n)
        if r is None or len(r[0]) < (4 if SMALL else 6): continue
        nets, t = r; k = len(nets); dmax = max(dp.get(b, 0.0) for b in nets); done = False
        for sz in ((4, 3, 2) if SMALL else (3, 2)):
            if done or sz >= k: continue
            if price(k - sz + 1) >= price(k) and not (SMALL and k <= 5): continue      # seven inputs to six is no gain
            for S in itertools.combinations(range(k), sz):
                if max(dp.get(nets[i], 0.0) for i in S) + 1.0 > dmax: continue
                rest, cols = columns(t, k, S)
                if len(set(cols)) != 2: continue
                h = [1 if cols[sv] == cols[0] else 0 for sv in range(1 << sz)]
                hn, hk = sorted_tt([nets[i] for i in S], h)
                m = next(((m, tk != hk) for m, tk in small.get(hn, ()) if m != n and m in N.cells
                          and (tk == hk or tk == tuple(1 - x for x in hk))), None)
                if m is None: continue
                m, minv = m; one = cols[0]; zero = next(c for c in cols if c != one); tt = []
                for v in range(1 << (len(rest) + 1)):
                    col = one if (v & 1) ^ minv else zero               # the existing cell is 1 where h is, or where it is not
                    tt.append((col >> (v >> 1)) & 1)
                N.sweep(setcell(n, [N.cells[m]['ports']['combout'][0]] + [nets[i] for i in rest], tt))
                assert m in N.cells, m
                kinds['reuse'].append(n); st['reused: a cell of %d inputs to %d' % (k, len(rest) + 1)] += 1
                st['cells narrowed by an existing cell'] += 1; done = True; break
def reuse_more():
    """Step 3 by a wider rule (NETOPT_NARROW_MORE=1): a plain cell of three inputs or more reads an existing plain
    cell m in place of some of its inputs wherever it is a function of m and fewer of its own inputs than it has
    now. m's inputs are a proper subset of the cell's (so no loop can form: every cell reads only cells of fewer
    original inputs), and m is ready no later than the cell's latest input. The input combinations of (m, the
    inputs kept) that cannot occur are filled with 0; they never reach the cell."""
    dp = arrival(N); small = collections.defaultdict(list); order = []
    for n in sorted(N.lc):
        if not N.pure(n): continue
        r = cell_tt(n)
        if r is None: continue
        if len(r[0]) >= 3: order.append((n, r))
        if 2 <= len(r[0]) <= 5:
            hn, tk = sorted_tt(*r); small[hn].append((n, tk))
    for n, (nets, t) in order:
        k = len(nets); dmax = max(dp.get(b, 0.0) for b in nets); best = None; snets = sorted(nets)
        for sz in range(2, min(k, 6)):
            for S in itertools.combinations(snets, sz):
                cand = small.get(S)
                if not cand or max(dp.get(x, 0.0) for x in S) + 1.0 > dmax: continue
                pos = [nets.index(x) for x in S]
                for m, tk in cand:
                    if m == n or m not in N.cells: continue
                    mv = [tk[sum(((a >> pos[j]) & 1) << j for j in range(sz))] for a in range(1 << k)]
                    for rs in range(0, (best[0] if best else k) - 1):
                        found = None
                        for R in itertools.combinations(range(k), rs):
                            seen = {}
                            for a in range(1 << k):
                                key = (mv[a],) + tuple((a >> i) & 1 for i in R)
                                if seen.setdefault(key, t[a]) != t[a]: seen = None; break
                            if seen is not None: found = (rs + 1, m, R, seen); break
                        if found: best = found; break
                    if best and best[0] <= 2: break
                if best and best[0] <= 2: break
            if best and best[0] <= 2: break
        if best is None: continue
        if not SMALL and k <= 5: continue
        if k >= 6 and not MORE and price(best[0]) >= price(k): continue
        cnt, m, R, seen = best; tt = []
        for v in range(1 << cnt):
            tt.append(seen.get((v & 1,) + tuple((v >> (j + 1)) & 1 for j in range(len(R))), 0))
        N.sweep(setcell(n, [N.cells[m]['ports']['combout'][0]] + [nets[i] for i in R], tt))
        assert m in N.cells, m
        kinds['reuse'].append(n); st['reused: a cell of %d inputs to %d' % (k, cnt)] += 1
        st['cells narrowed by an existing cell'] += 1
n0 = len(N.lc)
if ABSORB: absorb()
if SHARE: share()
if REUSE and MORE: reuse_more()
elif REUSE: reuse()
N.loopcheck()
for k in sorted(st): print('%6d  %s' % (st[k], k))
print(emit(N, sys.argv[1], sys.argv[2], sys.argv[3]))
import pickle
pickle.dump({k: sorted(set(v) & set(N.cells)) for k, v in kinds.items()}, open(sys.argv[3] + '.kinds', 'wb'))
print('restructuring: %d cells absorbed into their readers, %d cells narrowed by %d shared new cells, %d by an existing cell; logic cells %d -> %d'
      % (st['cells absorbed'], st['cells narrowed'], sum(v for k, v in st.items() if k.startswith('new cells')),
         st['cells narrowed by an existing cell'], n0, len(N.lc)))
