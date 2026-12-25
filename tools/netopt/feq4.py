#!/usr/bin/env python3
"""Prove or refute feq.py's candidate groups with BDDs over each group's own support, then count the logic cells
that would go if the proven duplicates were merged (polarity respected at non-LUT inputs).
A group whose BDDs pass the limit gets a second try the way seqeq.py proves a hint: shallow groups first, over a cut
a few levels below the group's nets, with every class proven so far as one variable. Equal over a cut is equal;
unequal over a cut decides nothing, so such a group stays undecided."""
import pickle, sys, collections
sys.setrecursionlimit(1000000)
cells, alias = pickle.load(open(sys.argv[1], 'rb'))
groups, buf, const, bufsrc = pickle.load(open(sys.argv[1] + '.feq', 'rb'))
LIMIT = int(sys.argv[2]) if len(sys.argv) > 2 else 300000
def res(s):
    inv = False; k = 0
    while s in alias and k < 16:
        s, i = alias[s]; inv ^= i; k += 1
    return s, inv
OUTS = ('combout', 'sumout', 'cout', 'shareout')
DIN = ('dataa', 'datab', 'datac', 'datad', 'datae', 'dataf', 'datag')
lc = {n: c for n, c in cells.items() if c['type'] == 'cyclonev_lcell_comb'}
drv = {}
for n, c in lc.items():
    for o in OUTS:
        if o in c['ports']: drv[c['ports'][o][0]] = (n, o)
class Over(Exception): pass
class BDD:
    def __init__(self):
        self.u = {}; self.n = [None, None]; self.memo = {}
    def mk(self, v, lo, hi):
        if lo == hi: return lo
        k = (v, lo, hi); r = self.u.get(k)
        if r is None:
            r = len(self.n); self.n.append(k); self.u[k] = r
            if r > LIMIT: raise Over()
        return r
    def var(self, v): return self.mk(v, 0, 1)
    def ite(self, f, g, h):
        if f == 1: return g
        if f == 0: return h
        if g == h: return g
        if g == 1 and h == 0: return f
        k = (f, g, h); r = self.memo.get(k)
        if r is not None: return r
        n = self.n
        v = n[f][0]
        if g > 1 and n[g][0] < v: v = n[g][0]
        if h > 1 and n[h][0] < v: v = n[h][0]
        def co(x, b):
            if x <= 1 or n[x][0] != v: return x
            return n[x][2] if b else n[x][1]
        r = self.mk(v, self.ite(co(f, 0), co(g, 0), co(h, 0)), self.ite(co(f, 1), co(g, 1), co(h, 1)))
        self.memo[k] = r
        return r
    def NOT(self, f): return self.ite(f, 0, 1)
    def XOR(self, f, g): return self.ite(f, self.NOT(g), g)
    def AND(self, f, g): return self.ite(f, g, 0)
    def OR(self, f, g): return self.ite(f, 1, g)
def prove(nets):
    """nets: [(net, inv)] -> list of classes (lists) proven equal, or None if over the limit"""
    B = BDD(); vid = {}; fn = {}
    def src(b):
        if b in ("1'b0", 'gnd'): return 0
        if b in ("1'b1", 'vcc'): return 1
        if b not in vid: vid[b] = len(vid)
        return B.var(vid[b])
    # variable order: depth-first from the members, inputs in port order (assigns ids on first visit)
    def walk(sig):
        b, inv = res(sig)
        if b in fn: return
        if b not in drv:
            fn[b] = src(b); return
        cell, port = drv[b]
        c = lc[cell]; P = c['ports']
        for p in ('cin', 'sharein') + DIN:
            if p in P: walk(P[p][0])
        def I(p):
            if p not in P: return None
            bb, ii = res(P[p][0])
            f = fn[bb]
            return B.NOT(f) if ii else f
        m = int(c['params']['lut_mask'], 16)
        def lut(bits, ins):
            k = len(ins)
            for i in range(k - 1, -1, -1):
                if ins[i] is None:
                    bits = [bits[j] for j in range(len(bits)) if (j >> i) & 1]
            ins = [x for x in ins if x is not None]
            t = bits
            for x in ins:
                t = [B.ite(x, t[i + 1], t[i]) for i in range(0, len(t), 2)]
            return t[0]
        bits = [(m >> i) & 1 for i in range(64)]
        ext = c['params'].get('extended_lut') == 'on'; sh = c['params'].get('shared_arith') == 'on'
        if 'combout' in P:
            if ext:
                f0 = lut(bits[0:16],  [I('dataa'), I('datab'), I('datac'), I('datad')])
                f1 = lut(bits[16:32], [I('dataa'), I('datab'), I('datag'), I('datad')])
                f2 = lut(bits[32:48], [I('dataa'), I('datab'), I('datac'), I('datad')])
                f3 = lut(bits[48:64], [I('dataa'), I('datab'), I('datag'), I('datad')])
                e, f = I('datae'), I('dataf')
                g0 = f1 if e is None else B.ite(e, f1, f0)
                g1 = f3 if e is None else B.ite(e, f3, f2)
                r = g1 if f is None else B.ite(f, g1, g0)
            else:
                r = lut(bits, [I('dataa'), I('datab'), I('datac'), I('datad'), I('datae'), I('dataf')])
            fn[P['combout'][0]] = r
        if any(o in P for o in ('sumout', 'cout', 'shareout')):
            f0 = lut(bits[0:16], [I('dataa'), I('datab'), I('datac'), I('datad')])
            if sh: a2 = I('sharein') if 'sharein' in P else 0
            else: a2 = B.NOT(lut(bits[32:48], [I('dataa'), I('datab'), I('datac'), I('dataf')]))
            ci = I('cin') if 'cin' in P else 0
            if 'sumout' in P: fn[P['sumout'][0]] = B.XOR(ci, B.XOR(f0, a2))
            if 'cout' in P: fn[P['cout'][0]] = B.OR(B.AND(ci, f0), B.OR(B.AND(ci, a2), B.AND(f0, a2)))
            if 'shareout' in P: fn[P['shareout'][0]] = lut(bits[32:48], [I('dataa'), I('datab'), I('datac'), I('datad')])
    try:
        for net, inv in nets: walk(net)
        by = collections.defaultdict(list)
        for net, inv in nets:
            f = fn[net]
            nf = B.NOT(f)                    # the complement can be what exceeds the limit
            key = min(f, nf)
            by[key].append((net, f != key))
    except Over:
        return None, len(vid)
    return [g for g in by.values() if len(g) > 1], len(vid)
proven = []; unknown = []; refuted = 0
for gi, (k, g) in enumerate(groups):
    r, nv = prove(g)
    if r is None: unknown.append((g, nv)); continue
    if not r: refuted += 1
    for sub in r: proven.append(sub)
print(len(groups), 'candidate groups:', len(proven), 'proven groups with', sum(len(g) - 1 for g in proven), 'duplicates;',
      refuted, 'groups refuted outright;', len(unknown), 'over the BDD limit')
if unknown:
    import os
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import nl
    X = nl.NL((cells, alias)); dp = X.depth(); clsnet = {}; kid = 0
    for g in proven:
        kid += 1
        for n, i in g: clsnet[n] = (kid, i ^ g[0][1])
    def below(nets, r):
        ins = set(); fr = set(nets)
        for lev in range(r):
            nx = set()
            for b in fr:
                d = X.drv.get(b)
                if d is None or d[0] in ins: continue
                ins.add(d[0])
                for p, ss in X.cells[d[0]]['ports'].items():
                    if p not in nl.LOUT: nx.add(X.res(ss[0])[0])
            fr = nx
        return ins
    def fns(g, inside, limit):
        B = nl.BDD(limit); vid = {}; fn = {}; nets = set(n for n, i in g)
        def V(key):
            if key not in vid: vid[key] = len(vid)
            return B.var(vid[key])
        def val(b0):
            st = [b0]
            while st:
                b = st[-1]
                if b in fn: st.pop(); continue
                if b in nl.CONST: fn[b] = nl.CONST[b]; st.pop(); continue
                d = X.drv.get(b); k = clsnet.get(b)
                if d is None: fn[b] = V(('L', b)); st.pop(); continue
                if k is not None and b not in nets:
                    f = V(('K', k[0])); fn[b] = B.NOT(f) if k[1] else f; st.pop(); continue
                if inside is not None and d[0] not in inside: fn[b] = V(('L', b)); st.pop(); continue
                c = X.cells[d[0]]; need = []
                for p, ss in c['ports'].items():
                    if p in nl.LOUT: continue
                    bb = X.res(ss[0])[0]
                    if bb not in fn and bb not in nl.CONST: need.append(bb)
                if need: st.extend(need); continue
                def I(p):
                    if p not in c['ports']: return None
                    bb, ii = X.res(c['ports'][p][0]); f = nl.CONST[bb] if bb in nl.CONST else fn[bb]
                    return B.NOT(f) if ii else f
                for o, f in nl.cell_fn(B, c, I).items(): fn[c['ports'][o][0]] = f
                st.pop()
            return fn[b0]
        return B, [val(n) for n, i in g]
    still = []; more = 0
    for g, nv in sorted(unknown, key=lambda x: max(dp.get(n, 0) for n, i in x[0])):
        gg = [x for x in g if x[0] in X.drv]; ok = None
        if len(gg) > 1:
            for r in (2, 3, 6, 10, 16):
                try:
                    B, fs = fns(gg, below([n for n, i in gg], r), 400000)
                    by = collections.defaultdict(list)
                    for (n, i), f in zip(gg, fs):
                        key = min(f, B.NOT(f)); by[key].append((n, f != key))       # the polarity is found here, as in prove()
                except nl.Over: break
                best = max(by.values(), key=len)
                if len(best) > 1: ok = best; break
        if ok is None: still.append((g, nv)); continue
        proven.append(ok); more += len(ok) - 1; kid += 1
        for n, i in ok: clsnet[n] = (kid, i ^ ok[0][1])
    print('second try, over cuts with proven classes as variables: %d more groups proven with %d duplicates; %d stay undecided'
          % (len(unknown) - len(still), more, len(still)))
    unknown = still
pickle.dump((proven, unknown), open(sys.argv[1] + '.proven', 'wb'))
