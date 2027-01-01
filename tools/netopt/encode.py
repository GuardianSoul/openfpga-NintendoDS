#!/usr/bin/env python3
"""encode.py IN.pkl IN.vqm OUT.vqm EXC ZEROS HOT [RTL.pkl] (seed letter x): selects as a code. A plain cell of six or seven inputs is a whole ALM; two cells of five
inputs with two nets in common are one, and so are two of four. Where several cells have the same nets S on three to five of their inputs, and S only chooses
between a few functions of the other inputs, the choice goes in as a code: some of S as they are (D) and one to three new nets, functions of S that all these
cells read. The usual case is a bus of three words, each with a select line of its own: three data and three selects a bit become three data and two code nets,
and two bits go in one ALM. restruct.py's step 2 (Share) is the case of one new net and no D.
"A few functions" is counted over the values of S that can come: what the logic up to DEEP levels before S, with at most MOST nets at its start, cannot
give is free. seqeq.py proves the result over the registers, where it holds as well.
Time (remap.py's estimate and HOT's limits): a cell may be ready no later than now, or only so late that every end behind it keeps ROOM (NETOPT_CODE_ROOM, 2.7 ns). The whole
netlist is then estimated again: the cells on a path that lost room it had not to spare are left as they were, and the step starts anew, until there is none.
The path check (xrob.py) sees unknown registers: the logic resplit.py's unknowns() fixes stays, and no code is made of a net that can be unknown there."""
import collections, heapq, itertools, math, os, pickle, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, DIN, LC, CONST, local_tt, emit, arrival
import remap
from late import PIN
from sooner import soft
from resplit import unknowns
MIN = int(os.environ.get('NETOPT_CODE_MIN', '2')); MOST, DEEP = (int(x) for x in os.environ.get('NETOPT_CODE_WINDOW', '12,4').split(','))
ROOM = float(os.environ.get('NETOPT_CODE_ROOM', '2.7')); EACH, SLIP = 8, .1     # the estimate is made anew after so many groups; what an end may lose
MUT = os.environ.get('NETOPT_CODE_MUT', '')                  # a planted bug (mutants.py): 'value' one cell wrong for one value of the code, 'reach' a value that comes taken for one that does not
half = lambda k: 1.0 if k >= 6 else .5
def cell_tt(N, n):
    """(input nets, truth table over them) of a plain cell; None when an input repeats or is a constant"""
    c = N.cells[n]; ins, tt = local_tt(c); nets = []; flip = 0
    for i, p in enumerate(ins):
        b, inv = N.res(c['ports'][p][0]); nets.append(b)
        if inv: flip |= 1 << i
    if len(set(nets)) != len(nets) or any(b in CONST for b in nets): return None
    return nets, [tt[a ^ flip] for a in range(len(tt))]
def mask(tt):
    m = 0
    for a in range(64):
        if tt[a & len(tt) - 1]: m |= 1 << a
    return '%016X' % m
class Reach:
    """which values of a few nets can come, by the logic before them"""
    def __init__(self, N): self.N, self.tts, self.pats, self.got = N, {}, {}, {}
    def tt(self, b):
        if b not in self.tts: d = self.N.drv.get(b); self.tts[b] = (cell_tt(self.N, d[0]) or 0) if d and self.N.pure(d[0]) else 0
        return self.tts[b]
    def __call__(self, S):
        if S in self.got: return self.got[S]
        leaves = list(S); lev = {b: 0 for b in S}; order = []; done = set()
        while True:
            best = None
            for b in leaves:
                r = lev[b] < DEEP and self.tt(b)
                if not r or any(x in done for x in r[0]): continue                       # (a net already opened below another: it stays free, which only allows more)
                k = (sum(x not in leaves for x in r[0]), lev[b], b)
                if len(leaves) - 1 + k[0] <= MOST and (best is None or k < best): best = k
            if not best: break
            b = best[2]; r = self.tt(b); leaves.remove(b); done.add(b); order.append((b, r))
            for x in r[0]:
                if x not in leaves: leaves.append(x)
                lev[x] = max(lev.get(x, 0), lev[b] + 1)
        n = len(leaves); full = (1 << (1 << n)) - 1
        if n not in self.pats: self.pats[n] = [sum(((1 << (1 << i)) - 1) << ((1 << i) + j) for j in range(0, 1 << n, 2 << i)) for i in range(n)]
        val = dict(zip(leaves, self.pats[n]))
        for b, (nets, tt) in reversed(order):
            o = 0
            for a, x in enumerate(tt):
                if x:
                    m = full
                    for i, y in enumerate(nets): m &= val[y] if a >> i & 1 else full ^ val[y]
                    o |= m
            val[b] = o
        R = []
        for sv in range(1 << len(S)):
            m = full
            for i, b in enumerate(S): m &= val[b] if sv >> i & 1 else full ^ val[b]
            R.append(m != 0)
        if MUT == 'reach' and all(R) is False: R[R.index(True)] = False
        self.got[S] = tuple(R); return self.got[S]
IDX = {}
def cols(r, S):
    """a cell's function of its other inputs, for every value of the nets S"""
    nets, t = r; k = len(nets); pos = tuple(nets.index(b) for b in S); q = IDX.get((k, pos))
    if q is None:
        rest = [i for i in range(k) if i not in pos]
        q = IDX[k, pos] = [[sum((sv >> j & 1) << i for j, i in enumerate(pos)) | sum((rv >> j & 1) << i for j, i in enumerate(rest)) for rv in range(1 << len(rest))] for sv in range(1 << len(pos))]
    return [tuple(t[a] for a in x) for x in q]
def least(tab, z):
    """a function of z inputs with free places (None) over as few of them as it can do with: (inputs, table)"""
    keep = list(range(z))
    for i in reversed(range(z)):
        k2 = [j for j in keep if j != i]; seen = {}
        if all(seen.setdefault(sum((sv >> j & 1) << p for p, j in enumerate(k2)), tab[sv]) == tab[sv] for sv in range(1 << z) if tab[sv] is not None): keep = k2
    t = [0] * (1 << len(keep))
    for sv in range(1 << z):
        if tab[sv]: t[sum((sv >> j & 1) << p for p, j in enumerate(keep))] = 1
    return tuple(keep), tuple(t)
def at(L, ts):
    """when a cell is ready whose inputs are there at ts (wires included)"""
    return soft([t + PIN[min(k, 6)] for k, t in enumerate(sorted(ts, reverse=True))])
class Code:
    def __init__(self, N, R, may, fixed, ban):
        self.N, self.R, self.L, self.may, self.idx = N, R, R.L, may, 0; self.more = remap.ROOM - ROOM; self.C = {}; self.small = {}; self.used = set(); self.reach = Reach(N); self.st = collections.Counter(); self.code = []; self.own = {}
        for n in sorted(N.lc):
            if not N.pure(n): continue
            r = cell_tt(N, n)
            if not r: continue
            if len(r[0]) >= 6:
                if N.cells[n]['ports']['combout'][0] not in fixed and n not in ban: self.C[n] = r
            elif len(r[0]) >= 2:
                o = sorted(range(len(r[0])), key=lambda j: r[0][j]); self.small.setdefault((tuple(r[0][j] for j in o), tuple(r[1][sum((sv >> p & 1) << j for p, j in enumerate(o))] for sv in range(1 << len(o)))), n)
        self.was = {n: self.L.of(N.cells[n]['ports']['combout'][0]) for n in self.C}; self.time()
        cnt = collections.Counter(b for n in self.C for b in self.C[n][0]); G = collections.defaultdict(list)
        for n, (nets, tt) in self.C.items():
            v = sorted(b for b in nets if cnt[b] >= MIN and b not in may)
            for z in (3, 4, 5):
                if len(nets) - z <= 3:
                    for S in itertools.combinations(v, z): G[S].append(n)
        self.G = {S: v for S, v in G.items() if len(v) >= MIN}
    def time(self):
        """the estimate over the netlist as it is now, and how late each cell may be ready: the ends keep the limits they had"""
        N, L = self.N, self.L; L.fan = {}; L.at = {b: t for b, t in L.at.items() if b not in N.drv and b not in L.thru}
        for b in list(N.drv) + list(L.thru): L.ready(b)
        self.tail = self.R.tails(); self.latest = {}
        for n in self.C:
            if n not in self.used and n in N.cells: o = N.cells[n]['ports']['combout'][0]; self.latest[n] = max(min(self.was[n], L.of(o)) + .02, self.more - self.tail.get(o, 1e9))
    def t(self, b): return self.L.of(b) + self.L.wire(b)
    def plan(self, S):
        """the best code for the cells that read S: (halves of ALMs saved, D, new nets, cells, the function each value of S stands for)"""
        z = len(S); R = self.reach(S); P = collections.defaultdict(list); best = (0, None)
        for n in self.G[S]:
            if n in self.used or n not in self.latest: continue
            c = cols(self.C[n], S); ids = {}; P[tuple(ids.setdefault(c[sv], len(ids)) if R[sv] else -1 for sv in range(1 << z)), len(self.C[n][0])].append(n)
        P = sorted(P.items(), key=lambda x: (-len(x[1]), x[0])); num = sum(len(v) for p, v in P)
        if num < MIN: return best
        wide = .85 + .12 * math.log2(num); T = [self.t(b) for b in S]
        for nd in range(z):
            for D in itertools.combinations(range(z), nd):
                dm = sum(1 << i for i in D); ready = at(self.L, [T[i] for i in range(z) if i not in D]) + wide
                for e in (1, 2, 3):
                    if nd + e >= z: continue
                    fine = [()] * (1 << z); served = []; g = -e * half(3)
                    for (p, k), v in P:
                        if k - z + nd + e > 5 or len(set(p) - {-1}) < 2: continue
                        v = [n for n in v if at(self.L, [ready] * e + [T[i] for i in D] + [self.t(b) for b in self.C[n][0] if b not in S]) <= self.latest[n]]
                        if not v: continue
                        f2 = [a + (b,) for a, b in zip(fine, p)]; seen = collections.defaultdict(set)
                        for sv in range(1 << z):
                            if R[sv]: seen[sv & dm].add(f2[sv])
                        if any(len(x) > 1 << e for x in seen.values()): continue
                        fine = f2; served += v; g += len(v) * (half(k) - half(k - z + nd + e))
                    if len(served) >= 2 and g > best[0] + 1e-9: best = (g, D, e, tuple(served), tuple(f if R[sv] else None for sv, f in enumerate(fine)))
        return best
    def bears(self, m, k):
        """may cell m get k more readers? Its wire then takes longer for those it has"""
        b = self.N.cells[m]['ports']['combout'][0]; f = len(self.N.rd.get(b, ())); d = .85 + .12 * math.log2(f + k) - self.L.wire(b)
        return d <= .02 or self.L.of(b) + d <= self.more - self.tail.get(b, 1e9)
    def codes(self, S, D, e, fine, k):
        """which number each function gets in each cube of D, so that the new nets read as few of S as can be; a net that is there already is taken"""
        z = len(S); dm = sum(1 << i for i in D); cubes = sorted({sv & dm for sv in range(1 << z)}); cl = [sorted({fine[sv] for sv in range(1 << z) if sv & dm == q and fine[sv] is not None}) for q in cubes]; best = None
        for assign in itertools.islice(itertools.product(*(list(itertools.permutations(range(1 << e), len(c))) for c in cl)), 4096):
            num = {(q, f): a for q, c, perm in zip(cubes, cl, assign) for f, a in zip(c, perm)}; hs = []; c = 0
            for j in range(e):
                keep, t = least([None if fine[sv] is None else num[sv & dm, fine[sv]] >> j & 1 for sv in range(1 << z)], z); nets = tuple(S[i] for i in keep)
                if len(keep) < 2: hs.append((nets, t, 'net' if keep else 'none', None)); continue               # one of S itself, or nothing at all
                m = next(((x, v) for v, x in ((0, self.small.get((nets, t))), (1, self.small.get((nets, tuple(1 - y for y in t))))) if x in self.N.cells and self.bears(x, k)), None)
                hs.append((nets, t, 'old' if m else 'new', m)); c += 0 if m else 10 + len(keep)
            if best is None or c < best[0]: best = (c, hs)
        return best[1]
    def apply(self, S, D, e, served, fine):
        N = self.N; z = len(S); hs = self.codes(S, D, e, fine, len(served)); names = []
        for nets, t, kind, m in hs:
            if kind == 'none': names.append(None); continue
            if kind == 'net': names.append(nets[0]); continue
            if kind == 'old': names.append(N.cells[m[0]]['ports']['combout'][0]); self.st['old'] += 1; continue
            path = served[0].rsplit('|', 1)[0] if '|' in served[0] else ''
            while True:
                net = path + '|netopt_d%d' % self.idx if path else 'netopt~d%d' % self.idx; inst = net + '_I'; self.idx += 1
                if inst not in N.cells and net not in N.drv and net not in N.alias and not N.rd.get(net): break
            N.cells[inst] = {'type': LC, 'ports': {**{p: [x] for p, x in zip(DIN, nets)}, 'combout': [net]}, 'params': {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': mask(t)}}
            N.lc.add(inst); N.drv[net] = (inst, 'combout'); self.L.at[net] = self.L.cell(nets); names.append(net); self.small[nets, t] = inst; self.st['new'] += 1; self.code.append(inst)
            for p, x in zip(DIN, nets): N.rd[x].add((inst, p, 0))
        for n in served:
            r = self.C[n]; k = len(r[0]); col = cols(r, S); rest = [x for x in r[0] if x not in S]; ins = [S[i] for i in D] + [x for j, x in enumerate(names) if x is not None and x not in names[:j] and x not in [S[i] for i in D]]
            pos = {x: i for i, x in enumerate(ins + rest)}; tt = [None] * (1 << len(pos))
            for sv in range(1 << z):
                if fine[sv] is None: continue
                a = sum(1 << pos[S[i]] for i in range(z) if S[i] in pos and sv >> i & 1)
                for x, (nets, t, kind, m) in zip(names, hs):
                    if x is not None and x not in S and t[sum((sv >> S.index(y) & 1) << p for p, y in enumerate(nets))] ^ (m[1] if m else 0): a |= 1 << pos[x]
                for rv in range(1 << len(rest)):
                    q = a | sum(1 << pos[y] for p, y in enumerate(rest) if rv >> p & 1); assert tt[q] in (None, col[sv][rv]), n; tt[q] = col[sv][rv]
            if MUT == 'value' and not self.used: tt[tt.index(1)] = 0
            c = N.cells[n]; P = c['ports']; old = [N.delin(n, p) for p in DIN if p in P]
            for p, x in zip(DIN, ins + rest): N.rd[x].add((n, p, 0))
            c['ports'] = {**{p: [x] for p, x in zip(DIN, ins + rest)}, 'combout': P['combout']}; c['params'].update(lut_mask=mask([x or 0 for x in tt]), extended_lut='off')
            N.sweep([x for x in old if x not in pos]); self.used.add(n); self.own[n] = S; self.st['%d inputs to %d' % (k, len(pos))] += 1; self.L.fan = {}
    def run(self):
        heap = []; groups = []
        for S in self.G:
            b = self.plan(S)
            if b[1] is not None: heap.append((-b[0], S))
        heapq.heapify(heap)
        while heap:
            g, S = heapq.heappop(heap); b = self.plan(S)
            if b[1] is None: continue
            if b[0] < -g - 1e-6: heapq.heappush(heap, (-b[0], S)); continue
            self.apply(S, *b[1:]); groups.append((b[0], len(b[3]), S, b[1], b[2], b[3][0]))
            if len(groups) % EACH == 0: self.time()
            b = self.plan(S)
            if b[1] is not None: heapq.heappush(heap, (-b[0], S))
        self.N.loopcheck(); return groups
def way(L, x, nets=False):
    """the cells (nets) on the longest way to net x"""
    out = []
    for _ in range(80):
        d = L.N.drv.get(x)
        if nets: out.append(x)
        elif d: out.append(d[0])
        q = [(p, i) for p, i in (L.ins(x) or ()) if i not in CONST and L.of(i) > -50]
        if not q: break
        x = max(q, key=lambda y: L.of(y[1]) if y[0] in ('cin', 'sharein') else L.of(y[1]) + L.wire(y[1]) + 1.0)[1]
    return out
def judge(C):
    """(the ends that have less room than before and less than ROOM, the cells to leave as they were: those that are ready later than before on
    a way that has too little, one on each way, the worst first)"""
    N, L, R = C.N, C.L, C.R; C.time(); bad = []; ban = set(); done = set()
    for b, ends in R.ends.items():
        if b not in N.drv: continue
        t = L.of(b); w = t + L.wire(b); one = len(N.rd.get(b, ())) == 1; r = min(m - (t if d and one else w) for m, d in ends)
        if R.room[b] - r > SLIP and r < ROOM - SLIP: bad.append((R.room[b] - r, b))
    bad += [(L.of(b) - t, b) for b, t in R.cap.items() if b in N.drv and L.of(b) - t > SLIP]
    late = sorted((-(L.of(o) + C.tail.get(o, -1e9)), n) for n in C.used for o in (N.cells[n]['ports']['combout'][0],) if L.of(o) > C.was[n] + SLIP / 2 and L.of(o) + C.tail.get(o, -1e9) > C.more + SLIP / 2)
    for _, n in late:
        if n in done: continue
        ban.add(n); done.add(n); o = N.cells[n]['ports']['combout'][0]; done |= set(way(L, o))
        for _ in range(80):                                                               # and the way on from it, to the end that is worst off
            q = [(C.tail.get(x, -1e9), x, m) for m, p, i in N.rd.get(o, ()) for x in C.R.outs(m, p)]
            if not q: break
            _, o, m = max(q); done.add(m)
    if bad and not ban:                                                                  # it is none of the cells themselves: a net with a reader more, one of them or a new cell,
        code = set(C.code)                                                               # and then it is those the new cell serves
        for m in {m for d, b in bad for x in way(L, b, True) for m, p, i in N.rd.get(x, ())}:
            if m in C.used: ban.add(m)
            elif m in code: ban |= {k for k, p, i in N.rd.get(N.cells[m]['ports']['combout'][0], ()) if k in C.used}
    return bad, ban
def main(argv):
    t0 = time.time(); may, fixed = unknowns(argv[1], argv[4], argv[5]) if argv[4] != '-' else ((), ()); ban = set(); rnd = 0; most = None
    while True:
        rnd += 1; N = NL(argv[1]); n0 = len(N.lc); R = remap.Rooms(N, argv[6])
        if len(argv) > 7:                                                                # (no end so far past the RTL synthesis's that deep.py stops the build)
            most = most or remap.deepest(N, R.L, argv[7])
            for b, m in most.items(): R.cap[b] = min(R.cap.get(b, 1e9), m)
        R.room = {b: min(m - R.late(b, 0.0, d) for m, d in v) for b, v in R.ends.items()}
        C = Code(N, R, may, fixed, ban); groups = C.run(); bad, new = judge(C)
        print('round %d: %d cells in %d groups, %d new cells; %d ends lost room, by up to %.2f ns, %d cells of theirs are left as they were; %.0fs' % (rnd, len(C.used), len(groups), C.st['new'], len(bad), max(bad)[0] if bad else 0, len(new), time.time() - t0)); sys.stdout.flush()
        if not bad: break
        if rnd >= 15 or not new: sys.exit('encode.py: no end to it (%s)' % max(bad)[1])
        ban |= new
    for k in sorted(C.st): print('%6d  %s' % (C.st[k], {'new': 'new cells', 'old': 'codes by a cell that was there'}.get(k, k)))
    for g, k, S, D, e, n in sorted(groups, key=lambda x: -x[0])[:40]: print('%5.1f %3d cells, %d of %d selects as they are and %d nets | %s' % (g, k, len(D), len(S), e, n[-70:]))
    print(emit(N, argv[1], argv[2], argv[3])); pickle.dump({'code': sorted(C.used & set(N.cells)), 'new': sorted(set(C.code) & set(N.cells))}, open(argv[3] + '.kinds', 'wb'))
    print('selects as a code: %d cells of six or seven inputs in %d groups now have five or fewer, by %d new cells (%d ALMs by whole and half); %d left as they were for time; logic cells %d -> %d; %.0fs'
          % (len(C.used), len(groups), C.st['new'], sum(g[0] for g in groups), len(ban), n0, len(N.lc), time.time() - t0))
if __name__ == '__main__': main(sys.argv)
