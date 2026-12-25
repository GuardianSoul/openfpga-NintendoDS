#!/usr/bin/env python3
"""resplit.py IN.pkl IN.vqm OUT.vqm [EXC.txt|-] [ZEROS|-] [LAST.kinds]: two or three logic cells that form one function
are split again at other places. One round; LAST.kinds (from the round before) limits it to the cones near its changes.

A cone is a plain cell (its root) and up to NETOPT_SPLIT_CELLS - 1 (2) more plain cells that only the cone reads, with
at most NETOPT_SPLIT_INPUTS (12) input nets together. Its function is worked out as one table, and the cheapest way to
build that table is looked for:
  new cell       a group S of two to five inputs goes through one new net where the rows of the table, one for each value
                 of S, fall into two classes that agree within themselves; or S and one more input that the rest reads
                 too: two classes for each value of it
  existing cell  a cell outside the cone that reads only inputs of the cone takes the place of two or more of them,
                 where it and the inputs that are left determine the table
and again on what is left, until it is one cell. A result is taken where it is cheaper by NETOPT_SPLIT_GAIN (0.03).
The prices (NETOPT_SPLIT_PRICE, for up to four, for five, six and seven inputs) follow what the fitter runs out of on a
full chip: halves of ALMs, two of which a cell of six or seven inputs takes, and inputs (NETOPT_SPLIT_WIRE for each); a
cell of five inputs is dearer than one of four because it needs a partner of three or fewer. So a cell of six and one
of four become two of five, the step's most common change.

Values that never occur: the logic up to NETOPT_SPLIT_CARE (3) levels before the cone's inputs, as far as it reads at
most NETOPT_SPLIT_LEAVES (14) nets, is run through every value of those nets, and the table counts only for the values
the cone's inputs then have (two of them may be decoded from the same bits). Those nets are free, so nothing is
assumed: every net that stays is the same function of the registers as before, and what is found for one cone holds
whatever becomes of the others. seqeq.py proves the result (every register, RAM, DSP and pin input the same function);
OUT.vqm.cuts tells it, for each root, the nets over which the two are the same.

Paths the timing analysis does not hold to one clock (EXC.txt, the constraints as xrob.py reads them; ZEROS, the
registers proven 0): xrob.py evaluates the inputs of registers, memories and DSP blocks with some launch points
unknown, a cell being known where all values of its unknown inputs give the same. For a cone with an input that can be
unknown there, the new cells are evaluated beside the old ones for every mix of 0, 1 and unknown on such inputs (that the
values which occur allow): the root must be known, with the same value, wherever it was. As a cell never gets less known when
an input gets more known, no pin the path check looks at can then get worse. Where the cheapest form fails that, the
cheapest one is taken in which no net that can be unknown is read on both sides of a split (that one never fails it).
Logic behind an asynchronous input or a pin stays as it is.

Timing is counted in levels (nl.py, arrival): a root is ready no later than before, or later where every path through it
stays NETOPT_SPLIT_SLACK (4) levels shorter than the deepest path into a register of the clock that takes it; a path into
a RAM, a DSP block or a pin never gets longer. And by late.py's estimate of the delays, carried on through all that reads
the root, no register's input gets later than it was where that is behind the limit for its clock (0.6 of its longest
paths), and none at all that a path from another clock ends at, nor an input of a RAM, a DSP block or a pin.

A table over L nets is an integer of 2^L bits; the first net is the highest bit of a place's number (plain Python: the
fit nodes do not all have numpy)."""
import sys, os, re, collections, functools, itertools, time, multiprocessing, pickle, math
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, DIN, LOUT, LC, CONST, local_tt, emit, arrival
from late import Late, PIN
def setting(k, d): return type(d)(os.environ.get(k, d))
MAXC, MAXL = setting('NETOPT_SPLIT_CELLS', 3), setting('NETOPT_SPLIT_INPUTS', 12)
GAIN, SLACK, WIRE = setting('NETOPT_SPLIT_GAIN', .03), setting('NETOPT_SPLIT_SLACK', 4.0), setting('NETOPT_SPLIT_WIRE', .02)
CARE, LEAVES = setting('NETOPT_SPLIT_CARE', 3), setting('NETOPT_SPLIT_LEAVES', 14)
PRICE = [float(x) for x in setting('NETOPT_SPLIT_PRICE', '.45,.5,.85,1').split(',')]
def cost(k): return PRICE[max(k - 4, 0)] + WIRE * k
LOW = {0: 0.0, 1: 0.0}                                          # the least that new cells for k inputs can cost
for _k in range(2, 40): LOW[_k] = min(cost(j) + LOW[_k - j + 1] for j in range(2, min(_k, 6) + 1))
def ones(L): return (1 << (1 << L)) - 1
def again(m, w, n):
    """the first w bits of m, again and again up to bit n"""
    while w < n: m |= m << w; w *= 2
    return m & ((1 << n) - 1)
@functools.lru_cache(None)
def zero(L, k): return again(ones(L - 1 - k), 2 << (L - 1 - k), 1 << L)         # the places where net k is 0
@functools.lru_cache(None)
def var(L, k): return ones(L) ^ zero(L, k)
def close(x, L, k):
    """table x, which has bits only where net k is 0, without that net"""
    for j in range(k - 1, -1, -1): x = (x | x >> (1 << (L - 2 - j))) & zero(L, j)
    return x
def parts(x, L, k): z = zero(L, k); return close(x & z, L, k), close(x >> (1 << (L - 1 - k)) & z, L, k)
def without(x, L, D):
    """table x where any value of the nets D gives a 1, for the other nets; places with a net of D at 1 stay, empty"""
    for k in D: x = (x | x >> (1 << (L - 1 - k))) & zero(L, k)
    return x
def lift(x, L, k, p):
    """table x with net k at place p < k of the order"""
    if k == p: return x
    z = zero(L, k); a = x & z; b = x >> (1 << (L - 1 - k)) & z
    for j in range(k - 1, p - 1, -1): z = zero(L, j); w = 1 << (L - 2 - j); a = (a | a >> w) & z; b = (b | b >> w) & z
    return a | b << (1 << (L - 1 - p))
def compose(t, k, of, full, i=0):
    """table t over k nets with a function (of[i], ones: full) for each of them"""
    if not t: return 0
    if t == ones(k): return full
    w = 1 << (k - 1); a = compose(t & ones(k - 1), k - 1, of, full, i + 1); b = compose(t >> w, k - 1, of, full, i + 1); return a ^ (a ^ b) & of[i]
def fold(on, off, refs, av):
    """without the inputs that the values which occur do not need; on, off: where the function is 1, 0 (neither: never)"""
    best = None
    for order in ((0, 1) if on | off != ones(len(refs)) else (0,)):     # with values that never occur the order matters: first to last, last to first
        a, b, r, v = on, off, list(refs), list(av); k = 0 if order == 0 else len(r) - 1
        while 0 <= k < len(r):
            L = len(r); z = zero(L, k); w = 1 << (L - 1 - k)
            if not (a & b >> w & z or b & a >> w & z): a = close((a | a >> w) & z, L, k); b = close((b | b >> w) & z, L, k); del r[k], v[k]; k -= order
            else: k += 1 if order == 0 else -1
        if best is None or len(r) < len(best[2]): best = (a, b, r, v)
    return best
def two(on, off):
    """the rows in two classes, no two rows of one class different where both occur: a class for every row, or None"""
    n = len(on); cl = [None] * n; A = [0, 0]; B = [0, 0]; left = list(range(n))
    while left:
        forced = False; rest = []
        for i in left:
            a = (on[i] & A[1]) | (off[i] & A[0]); b = (on[i] & B[1]) | (off[i] & B[0])
            if a and b: return None
            if a: cl[i] = 1; B[0] |= on[i]; B[1] |= off[i]; forced = True
            elif b: cl[i] = 0; A[0] |= on[i]; A[1] |= off[i]; forced = True
            else: rest.append(i)
        if not forced and rest:                                 # a row that agrees with both: to the first class
            i = rest.pop(0); cl[i] = 0; A[0] |= on[i]; A[1] |= off[i]
        left = rest
    return cl
class Front:
    """(on, off) with the nets S before the others, for one S after the other: what an S has in common with the last one is there already"""
    def __init__(self, on, off, L): self.L = L; self.S = (); self.T = [(on, off)]
    def at(self, S):
        i = 0; T = self.T
        while i < len(S) and i < len(self.S) and S[i] == self.S[i]: i += 1
        del T[i + 1:]; self.S = S
        for p in range(i, len(S)): T.append(tuple(lift(x, self.L, S[p], p) for x in T[p]))
        return T[-1]
def split(F, S):
    """(on, off) with the nets S (in order) behind one new net (the first), and that net's (on, off), or None"""
    on, off = F.at(S); n = len(S); w = 1 << (F.L - n); full = (1 << w) - 1; m0 = on & full; z0 = off & full; a = b = lo = no = c = 0
    for i in range(1 << n):
        m = on >> i * w & full; z = off >> i * w & full
        if m & z0 or z & m0:                                    # the rows that differ from the first must agree
            a |= m; b |= z; c |= 1 << i
            if a & b: return None
        else: lo |= m; no |= z
    if on | off == ones(F.L): return lo | a << w, no | b << w, c, ones(n) ^ c
    M = [on >> i * w & full for i in range(1 << n)]; Z = [off >> i * w & full for i in range(1 << n)]; cl = two(M, Z)
    if cl is None: return None
    a = b = lo = no = c = d = 0
    for i, x in enumerate(cl):
        if x: a |= M[i]; b |= Z[i]; c |= (M[i] | Z[i] != 0) << i
        else: lo |= M[i]; no |= Z[i]; d |= (M[i] | Z[i] != 0) << i
    return lo | a << w, no | b << w, c, d
class Search:
    """the cheapest network for one table; near(refs) gives the existing cells that read only nets of refs. may: inputs that
    can be unknown, none of which may then be read on both sides of a split"""
    def __init__(self, near, ready, limit, may=()): self.near, self.ready, self.limit, self.may = near, ready, limit, set(may); self.ids = 0
    def run(self, on, off, refs, av, budget, left):
        """(cost, refs, table, new cells [(id, refs, table)]) below budget with at most left cells, or None. An input is
        a net name or the number of a new cell"""
        on, off, refs, av = fold(on, off, refs, av); L = len(refs); best = None; late = self.limit + 1e-6
        if L <= 6 and (not av or max(av) + 1 <= late) and cost(L) < budget - 1e-9: best = (cost(L), refs, on, []); budget = best[0]
        if L < 3 or budget <= cost(2): return best
        for net, sup, tab in self.near([r for r in refs if not isinstance(r, int)]):
            at = self.ready(net)
            if at + 1 > late or net in refs: continue
            ax = [refs.index(b) for b in sup]; v = compose(tab, len(sup), [var(L, i) for i in ax], ones(L)); hit = None
            for sz in range(len(ax), 1, -1):
                for D in itertools.combinations(ax, sz):
                    if self.may and any(refs[i] in self.may for i in ax if i not in D): continue
                    new = []
                    for q in (ones(L) ^ v, v):
                        hi = without(on & q, L, D); lo = without(off & q, L, D)
                        if hi & lo: break
                        new.append((hi, lo))
                    if len(new) == 2:
                        R = tuple(i for i in range(L) if i not in D); hit = [R]
                        for x, y in zip(*new):
                            for j, k in enumerate(sorted(D, reverse=True)): x = close(x, L - j, k); y = close(y, L - j, k)
                            hit.append(x | y << (1 << len(R)))
                        break
                if hit: break
            if hit is None: continue
            if self.may and any(b in self.may for b in sup): self.may.add(net)
            r = self.run(hit[1], hit[2], [net] + [refs[i] for i in hit[0]], [at] + [av[i] for i in hit[0]], budget, left)
            if r is not None: best = r; budget = r[0]
        if left < 2 or L < 4: return best
        ax = tuple(range(L)); F = Front(on, off, L); H = {}
        def both(S, s):
            """the same with net s on both sides: s is the first, the new net the second"""
            if s not in H: H[s] = [Front(a, b, L - 1) for a, b in zip(parts(on, L, s), parts(off, L, s))]
            S = tuple(x - (x > s) for x in S); a = split(H[s][0], S)
            if a is None: return None
            b = split(H[s][1], S); return None if b is None else tuple(x | y << w for x, y, w in zip(a, b, (1 << (L - len(S)),) * 2 + (1 << len(S),) * 2))
        for bs in range(min(5, L - 1), 1, -1):
            f = L - bs + 1
            if cost(bs) + LOW[f] >= budget - 1e-9 or f > 6 + 5 * (left - 2): continue
            for S in itertools.combinations(ax, bs):
                at = max(av[x] for x in S) + 1
                if at + 1 > late: continue
                R = tuple(x for x in ax if x not in S); h = split(F, S)
                if h is not None: tries = [(h, None)]
                elif bs <= 4 and cost(bs + 1) + LOW[f] < budget - 1e-9: tries = [(None, s) for s in R if max(at, av[s] + 1) + 1 <= late and refs[s] not in self.may]
                else: continue
                for h, s in tries:
                    if s is None: X, Q, a1 = [refs[i] for i in S], R, at
                    else:
                        Q = tuple(x for x in R if x != s); h = both(S, s); X, a1 = [refs[s]] + [refs[i] for i in S], max(at, av[s] + 1)
                        if h is None: continue
                    g = fold(h[2], h[3], X, [0] * len(X)); own = cost(len(g[2]))
                    if len(g[2]) < 2 or own >= budget - 1e-9: continue
                    self.ids += 1; y = self.ids; pre = [] if s is None else [refs[s]]
                    if self.may and any(b in self.may for b in g[2]): self.may.add(y)
                    r = self.run(h[0], h[1], pre + [y] + [refs[i] for i in Q], ([] if s is None else [av[s]]) + [a1] + [av[i] for i in Q], budget - own, left - 1)
                    if r is not None: best = (r[0] + own, r[1], r[2], r[3] + [(y, g[2], g[0])]); budget = best[0]
        return best
def known(t, k, vals, full, i=0):
    """(can be 0, can be 1) of a cell with table t over k nets, from the same of its inputs: over every value of the unknown ones"""
    if not t: return full, 0
    if t == ones(k): return 0, full
    c0, c1 = vals[i]; z = known(t & ones(k - 1), k - 1, vals, full, i + 1); o = known(t >> (1 << (k - 1)), k - 1, vals, full, i + 1)
    return c0 & z[0] | c1 & o[0], c0 & z[1] | c1 & o[1]
def unknowns(pkl, exc, zeros):
    """(nets that can be unknown in the path check for some register, memory or DSP input, nets whose logic must stay)"""
    import xrob
    S = xrob.Side(pkl, xrob.readzeros(zeros)); R = xrob.Rules(exc, (S,)); N = S.N; may = set(); fixed = set(); roots = collections.defaultdict(set)
    def behind(b):
        d = N.drv.get(b)
        if d is not None: return [N.res(x)[0] for p, ss in N.cells[d[0]]['ports'].items() if p not in LOUT for x in ss]
        k = S.launch(b); return [N.res(x)[0] for x in S.through(k)] if k[0] in ('mlab', 'dsp') else []
    for (cell, port, i), (s, cls, ck) in S.pins().items():
        b = N.res(s)[0]
        if b in CONST: continue
        if cls == 'sync': roots[R.sig(S, cell, ck)].add(b)
        elif b in N.drv:
            stk = [b]
            while stk:
                x = stk.pop()
                if x in fixed or x in CONST: continue
                fixed.add(x); stk += behind(x)
    for sig, bs in roots.items():
        unk = {}
        for b0 in bs:
            stk = [b0]
            while stk:
                b = stk[-1]
                if b in unk: stk.pop(); continue
                if b in CONST: unk[b] = False; stk.pop(); continue
                ins = behind(b); need = [x for x in ins if x not in unk]
                if need: stk += need; continue
                unk[b] = any(unk[x] for x in ins) or (b not in N.drv and R.unknown(S, b, sig)); stk.pop()
        may |= {b for b, u in unk.items() if u}
    return may, fixed
class Net:
    """the netlist with, for each plain cell, its input nets and its table over them, and each net's arrival and the
    latest arrival its paths allow"""
    def __init__(self, pkl):
        self.N = N = NL(pkl); self.F = {}; self.arr = arrival(N); self.lib = None; self.may = set(); self.fixed = set()
        for n in N.lc:
            if N.pure(n): self.F[n] = self.fn(n)
        deep = collections.Counter(); self.lim = {}
        ck = lambda c: N.res(c['ports']['clk'][0])[0]
        for n, c in N.cells.items():
            if c['type'] == 'dffeas' and 'd' in c['ports']: deep[ck(c)] = max(deep[ck(c)], self.arr.get(N.res(c['ports']['d'][0])[0], 0.0))
        for n, c in N.cells.items():
            if n in N.lc: continue
            for p, ss in c['ports'].items():
                for s in ss:
                    b = N.res(s)[0]; a = self.arr.get(b, 0.0); x = a
                    if c['type'] == 'dffeas' and p in ('d', 'asdata', 'sclr', 'sload', 'ena'): x = max(a, deep[ck(c)] - SLACK - (1.0 if p == 'ena' else 0.0))
                    self.lim[b] = min(self.lim.get(b, 1e9), x)
        for b in N.asink: self.lim[b] = min(self.lim.get(b, 1e9), self.lim.get(b, self.arr.get(b, 0.0)))
        self.req = {}
        for b0 in list(N.drv):
            stk = [b0]
            while stk:
                b = stk[-1]
                if b in self.req: stk.pop(); continue
                need = [o for o, w in self.outs(b) if o not in self.req]
                if need: stk.extend(need); continue
                self.req[b] = min([self.lim.get(b, 1e9)] + [self.req[o] - w for o, w in self.outs(b)]); stk.pop()
    def outs(self, b):
        """(net, levels) for every logic cell output that depends on net b"""
        N = self.N
        for n, p, i in N.rd.get(b, ()):
            if n in N.lc:
                P = N.cells[n]['ports']
                for o in LOUT:
                    if o in P: yield P[o][0], 0.1 if p in ('cin', 'sharein') and o != 'combout' else 1.0
    def fn(self, n):
        c = self.N.cells[n]; ins, tt = local_tt(c); src = [self.N.res(c['ports'][p][0]) for p in ins]; nets = list(dict.fromkeys(b for b, i in src if b not in CONST)); k = len(nets)
        of = [(ones(k) if CONST[b] else 0) ^ (ones(k) if i else 0) if b in CONST else var(k, nets.index(b)) ^ (ones(k) if i else 0) for b, i in src]
        a = compose(sum(1 << j for j, x in enumerate(tt) if x), len(ins), of[::-1], ones(k)); a, _, nets, _ = fold(a, ones(k) ^ a, nets, nets); return nets, a
    def out(self, n): return self.N.cells[n]['ports']['combout'][0]
    def inner(self, n, S):
        """is cell n read by cells of S only?"""
        o = self.out(n); rs = self.N.rd.get(o, ()); return o not in self.N.asink and bool(rs) and all(r[0] in S for r in rs)
    def cones(self, n):
        """every set of up to MAXC cells with root n that nothing outside reads but for the root"""
        seen = {frozenset((n,))}; todo = [(n,)]; res = [(n,)]
        while todo:
            S = todo.pop()
            if len(S) == MAXC: continue
            for m in S:
                for b in self.F[m][0]:
                    d = self.N.drv.get(b)
                    if d is None or d[0] in S or d[0] not in self.F or not self.inner(d[0], S): continue
                    T = S + (d[0],); f = frozenset(T)
                    if f not in seen: seen.add(f); todo.append(T); res.append(T)
        return res
    def table(self, S):
        ins = {self.out(m): m for m in S[1:]}; al = []
        for m in S:
            for b in self.F[m][0]:
                if b not in ins and b not in al: al.append(b)
        if len(al) > MAXL + 2: return None
        L = len(al); val = {b: var(L, i) for i, b in enumerate(al)}
        def ev(m):
            nets, a = self.F[m]
            for b in nets:
                if b not in val: val[b] = ev(ins[b])
            return compose(a, len(nets), [val[b] for b in nets], ones(L))
        return al, ev(S[0])
    def care(self, al):
        """which values the nets al have together: those the logic up to CARE levels before them can give, its inputs (at most
        LEAVES) free"""
        L = len(al); lev = {b: 0 for b in al}; leaf = list(al); cells = {}
        while True:
            best = None
            for b in leaf:
                d = self.N.drv.get(b)
                if d is None or d[0] not in self.F or lev[b] >= CARE: continue
                ins = self.F[d[0]][0]; new = [x for x in ins if x not in lev]; k = (len(new) - 1, -(len(ins) - len(new)), lev[b], leaf.index(b))
                if len(leaf) - 1 + len(new) <= LEAVES and (best is None or k < best[0]): best = (k, b, d[0], new)
            if best is None: break
            _, b, n, new = best; leaf.remove(b); cells[b] = n
            for x in self.F[n][0]: lev[x] = min(lev.get(x, 99), lev[b] + 1)
            leaf += new
        if not cells: return None, leaf
        W = len(leaf); val = {b: var(W, i) for i, b in enumerate(leaf)}
        def ev(b):
            if b not in val:
                nets, a = self.F[cells[b]]; val[b] = compose(a, len(nets), [ev(x) for x in nets], ones(W))
            return val[b]
        def there(m, i):                                        # m: the values of the leaves that give the nets before i theirs
            if not m or i == L: return int(m != 0)
            v = ev(al[i]); return there(m & ~v, i + 1) | there(m & v, i + 1) << (1 << (L - 1 - i))
        return there(ones(W), 0), leaf
    def library(self):
        """the plain cells by the least read of their inputs: near() then looks at few"""
        self.lib = collections.defaultdict(list)
        for n, (nets, a) in sorted(self.F.items()):
            if 2 <= len(nets) <= 6: self.lib[min(nets, key=lambda b: (len(self.N.rd.get(b, ())), b))].append((n, self.out(n), nets, a, frozenset(nets)))
    def one(self, S):
        """(gain, cone, network, nets over which it is the same) for a cone, or None"""
        o = self.out(S[0])
        if o in self.fixed: return None
        t = self.table(S)
        if t is None: return None
        al, t = t; may = [b for b in al if b in self.may]; c, leaf = self.care(al) if CARE else (None, al); full = ones(len(al))
        if c is None: c = full
        old = sum(cost(len(self.F[m][0])) for m in S); r = self.search(S, al, t, c, old, ())
        if r is None: return None
        assert self.asknown(S, al, (), c, r), (S, r)                       # the network gives the table back
        if may and not self.asknown(S, al, may, c, r):
            r = self.search(S, al, t, full, old, may)
            if r is None or not self.asknown(S, al, may, c, r): return None
        return (old - r[0], S, r, leaf)
    def search(self, S, al, t, c, old, may):
        """the cheapest network for table t over the nets al where c, or None"""
        on, off, al, av = fold(t & c, c & ~t, al, [self.arr.get(b, 0.0) for b in al]); o = self.out(S[0])
        if len(al) > MAXL or len(al) < 2: return None
        def near(refs):
            q = set(refs); return [(x[1], x[2], x[3]) for b in refs for x in self.lib.get(b, ()) if x[4] <= q and x[0] not in S]
        return Search(near, lambda b: self.arr.get(b, 0.0), max(self.arr.get(o, 0.0), self.req.get(o, 0.0)), may).run(on, off, al, av, old - GAIN, len(S) + 1)
    def asknown(self, S, al, may, c, r):
        """with every value of the nets al that occurs, and every mix of 0, 1 and unknown on the nets may: is the network r
        known, and the same, wherever the cells S are?"""
        n = 1
        for b in al: n *= 3 if b in may else 2
        if n > 4000000: return False
        full = (1 << n) - 1; val = {}; w = 1
        for b in reversed(al):                                  # w places for each value of b: 0, 1 and, in may, unknown
            u = b in may; m = (1 << w) - 1; k = 3 * w if u else 2 * w; val[b] = again(m | m << 2 * w if u else m, k, n), again(m << w | m << 2 * w if u else m << w, k, n); w = k
        cells = {self.out(m): self.F[m] for m in S[1:]}
        def ev(b, own):
            if b in val: return val[b]
            nets, a = own[b] if b in own else self.F[self.N.drv[b][0]]; v = known(a, len(nets), [ev(x, own) for x in nets], full)
            if b in own: own['done'].append(b)
            val[b] = v; return v
        def top(nets, a, own):
            own['done'] = []; v = known(a, len(nets), [ev(x, own) for x in nets], full)
            for b in own['done']: del val[b]
            return v
        o0, o1 = top(*self.F[S[0]], cells); n0, n1 = top(r[1], r[2], {y: (rs, a) for y, rs, a in r[3]})
        worse = n0 & ~o0 | n1 & ~o1; return not (worse and worse & known(c, len(al), [val[b] for b in al], full)[1])       # (the last: some value that occurs is among them)
    def later(self, b, a):
        """net b is ready at a: so is all behind it"""
        stk = [(b, a)]
        while stk:
            b, a = stk.pop()
            if a <= self.arr.get(b, 0.0) + 1e-9: continue
            self.arr[b] = a; stk += [(o, a + w) for o, w in self.outs(b)]
    def sooner(self, b, a):
        """net b must be ready at a: so must all before it"""
        stk = [(b, a)]
        while stk:
            b, a = stk.pop()
            if a >= self.req.get(b, 1e9) - 1e-9: continue
            self.req[b] = a; d = self.N.drv.get(b)
            if d is None: continue
            P = self.N.cells[d[0]]['ports']
            stk += [(self.N.res(s)[0], a - (0.1 if p in ('cin', 'sharein') and d[1] != 'combout' else 1.0)) for p, ss in P.items() if p not in LOUT for s in ss]
class Clocked:
    """late.py's estimate, kept up to date with the changes: cap[net] is the latest it may be ready"""
    def __init__(self, N, eps=.01):
        self.N = N; self.L = L = Late(N); self.eps = eps; self.cap = {}
        for n, c in N.cells.items():
            if n in N.lc: continue
            reg = c['type'] == 'dffeas' and n in L.ck; pins = L.pins(n) if reg else {}; far = reg and L.foreign(n)
            for p, ss in c['ports'].items():
                for s in ss:
                    b = N.res(s)[0]
                    if b not in N.drv: continue
                    self.cap[b] = min(self.cap.get(b, 1e9), L.at[b] + (max(0.0, L.limit[L.ck[n]] - pins[p]) if p in pins and not far else 0.0))
        for b in N.asink:
            if b in N.drv: self.cap[b] = L.at[b]
    def root(self, S, own, new, refs):
        """when the root of cone S is ready once the cells `new` (net, inputs) and its new inputs refs are there"""
        reads = collections.Counter(b for _, rs in new for b in set(rs)); reads.update(set(refs)); was = collections.Counter(b for m in S for b in own[m]); t = {}
        def there(b):
            n = reads[b] + (0 if isinstance(b, int) else len(self.N.rd.get(b, ())) - was[b])
            if not isinstance(b, int) and b not in self.N.drv and self.L.of(b) > 0: return self.L.of(b)          # a block's output has its wire in it
            return (t[b] if isinstance(b, int) else self.L.of(b)) + (.60 if n <= 1 else .85 + .12 * math.log2(n))
        cell = lambda rs: max((x + PIN[min(k, 6)] for k, x in enumerate(sorted(map(there, rs), reverse=True))), default=0.0)
        for y, rs in new: t[y] = cell(rs)
        return cell(refs), t
    def move(self, o, a):
        """net o is ready at a: carried on to all behind it. False, and nothing changed, where one of them may not be so late"""
        at = self.L.at; log = {o: at[o]}; at[o] = a; stk = [o]; ok = a <= self.cap.get(o, 1e9) + self.eps
        while stk and ok:
            b = stk.pop()
            for n, p, i in self.N.rd.get(b, ()):
                if n not in self.N.lc: continue
                P = self.N.cells[n]['ports']
                for q in LOUT:
                    if q not in P: continue
                    x = P[q][0]; old = at.pop(x); self.L.ready(x)
                    if abs(at[x] - old) < 1e-9: at[x] = old; continue
                    log.setdefault(x, old)
                    if at[x] > self.cap.get(x, 1e9) + self.eps: ok = False
                    stk.append(x)
        if not ok: at.update(log)
        return ok
_NET = None
def _one(S): return _NET.one(S)
def hexmask(t, k): return '%016X' % compose(t, k, [var(6, 5 - i) for i in range(k)], ones(6))
def main(argv):
    global _NET
    t0 = time.time(); G = Net(argv[1]); N = G.N; st = collections.Counter(); kinds = {'split': [], 'new': []}; n0 = len(N.lc); cuts = {}
    idx = 1 + max([int(m.group(1)) for m in (re.search(r'netopt_s(\d+)$', b) for b in N.drv) if m] or [-1])       # (a name freed in this round is not used again)
    if len(argv) > 4 and argv[4] != '-':
        G.may, G.fixed = unknowns(argv[1], argv[4], argv[5] if len(argv) > 5 else '-')
        print('%d nets can be unknown in the path check, the logic of %d stays; %.0fs' % (len(G.may & set(N.drv)), len(G.fixed & set(N.drv)), time.time() - t0)); sys.stdout.flush()
    last = pickle.load(open(argv[6], 'rb')) if len(argv) > 6 else None
    if last is not None: near, dirty = set(last['nets']), set(last['cells'])
    G.library(); _NET = G; logic = set(N.drv); jobs = []; T = Clocked(N)
    for n in sorted(G.F):
        for S in G.cones(n):
            if len(S) == 1 and len(G.F[n][0]) < 3: continue
            # after the first round only the cones that have a changed cell or two nets of one
            if last is None or any(m in dirty for m in S) or len({b for m in S for b in G.F[m][0]} & near) >= 2: jobs.append(S)
    with multiprocessing.get_context('fork').Pool(int(os.environ.get('NETOPT_WORKERS', '4'))) as pool:
        res = [r for r in pool.imap(_one, jobs, chunksize=64) if r is not None]
    res.sort(key=lambda r: (-round(r[0], 6), r[1])); dirty = set(); near = set(); got = 0.0; cnt = 0
    for gain, S, (c, refs, t, new), leaf in res:
        if any(m in dirty or m not in N.cells for m in S) or not all(G.inner(m, S) for m in S[1:]): continue
        o = G.out(S[0]); own = {b for m in S for b in G.F[m][0]}; used = {b for _, rs, _ in new + [(0, refs, t)] for b in rs if not isinstance(b, int)}
        if any(N.drv.get(b, (None,))[0] in dirty for b in used - own) or any(b in logic and b not in N.drv for b in used): continue     # a cell it needs has changed or is gone
        at = {}; ready = lambda b: at[b] if isinstance(b, int) else G.arr.get(b, 0.0); now = max(G.arr.get(o, 0.0), G.req.get(o, 0.0))
        for y, rs, _ in reversed(new): at[y] = max(ready(b) for b in rs) + 1
        a = max([ready(b) for b in refs] + [-1]) + 1
        if a > now + 1e-6: st['changes given up: too late by now'] += 1; continue
        ns, tn = T.root(S, {m: G.F[m][0] for m in S}, [(y, rs) for y, rs, _ in reversed(new)], refs)
        if not T.move(o, ns): st['changes given up: a late path would get longer'] += 1; st['  ALMs by the prices in them'] += gain; continue
        path = S[0].rsplit('|', 1)[0] if '|' in S[0] else ''; name = {}
        for y, rs, a2 in reversed(new):
            while True:
                net = (path + '|' if path else '') + 'netopt_s%d' % idx; inst = net + '_I'; idx += 1
                if inst not in N.cells and net not in N.drv and net not in N.alias and not N.rd.get(net): break
            name[y] = net; nets = [name.get(b, b) for b in rs]
            N.cells[inst] = {'type': LC, 'ports': {**{p: [b] for p, b in zip(DIN, nets)}, 'combout': [net]}, 'params': {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': hexmask(a2, len(nets))}}
            N.lc.add(inst); N.drv[net] = (inst, 'combout'); G.F[inst] = (nets, a2); G.arr[net] = at[y]; T.L.at[net] = tn[y]; dirty.add(inst); near |= set(nets) | {net}; kinds['new'].append(inst); st['new cells'] += 1
            for p, b in zip(DIN, nets): N.rd[b].add((inst, p, 0))
        c = N.cells[S[0]]; lost = [N.delin(S[0], p) for p in DIN if p in c['ports']]; nets = [name.get(b, b) for b in refs]
        for p, b in zip(DIN, nets): N.rd[b].add((S[0], p, 0))
        c['ports'] = {**{p: [b] for p, b in zip(DIN, nets)}, 'combout': [o]}; c['params'].update(lut_mask=hexmask(t, len(nets)), extended_lut='off')
        N.sweep([b for b in lost if b not in nets]); assert not any(m in N.cells for m in S[1:]), S
        for m in S[1:]: G.F.pop(m)
        G.F[S[0]] = (nets, t); dirty |= set(S); near |= set(nets) | {o}; kinds['split'].append(S[0]); cuts[o] = leaf; G.later(o, a); G.req[o] = 1e9; G.sooner(o, now)
        got += gain; cnt += 1; st['cones of %d cells split again into %d' % (len(S), len(new) + 1)] += 1
        if used - own: st['  of them with an existing cell'] += 1
        if own & G.may: st['  of them with an input that can be unknown in the path check'] += 1
    N.loopcheck(); st['ALMs by the prices'] += got; st['changed'] += cnt
    late = [b for b in G.arr if b in N.drv and G.arr[b] > max(G.req.get(b, 1e9), 0) + 1e-6]; assert not late, late[:3]
    print('%d cones, %d with a cheaper form, %.0fs' % (len(jobs), len(res), time.time() - t0))
    for k in sorted(st): print('%8.1f  %s' % (st[k], k))
    print(emit(N, argv[1], argv[2], argv[3]))
    kinds = {k: sorted(set(v) & set(N.cells)) for k, v in kinds.items()}
    pickle.dump({**kinds, 'nets': sorted(near), 'cells': sorted(dirty)}, open(argv[3] + '.kinds', 'wb')); pickle.dump({o: cuts[o] for o in sorted(cuts) if o in N.drv}, open(argv[3] + '.cuts', 'wb'))
    print('cones split again: %d, with %d new cells: %.0f ALMs by the prices; logic cells %d -> %d' % (cnt, st['new cells'], got, n0, len(N.lc)))
if __name__ == '__main__': main(sys.argv)
