#!/usr/bin/env python3
"""pairs.py NETLIST.pkl OUT.pkl [WORKERS]: pairs of registers of one clock that are never 1 together from power-up on,
whatever the inputs do. Candidates: two registers (both power up low, neither has a preset or an asynchronous load)
that one logic cell reads within two levels. A pair leaves the set when both next values can be 1 in a state where
every pair still in the set holds: first by random states that satisfy every pair (cheap), then exactly, with a BDD
of "both next values are 1" over the register outputs and free nets (RAM, DSP, pins), under the pairs among the
cone's own registers of that clock as the hypothesis; registers of other clocks are free. A BDD over the limit
counts as "can be 1" (the pair leaves), so the result is sound. When a sweep removes nothing the set is inductive:
it holds at power-up (all 0), an asynchronous clear keeps it, and every clock edge keeps it. OUT is the sorted list
of the pairs as register output nets. pairscheck.py proves the result independently."""
import sys, os, pickle, collections, time, random, itertools, multiprocessing
PKL, OUT = sys.argv[1], sys.argv[2]; WORKERS = int(sys.argv[3]) if len(sys.argv) > 3 else 4; W = 64
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, BDD, Over, cell_fn, DIN, LOUT, LC, CONST
sys.setrecursionlimit(100000)
LIM = int(os.environ.get('NETOPT_PAIRS_LIMIT', '30000'))
N = NL(PKL); MASK = (1 << (W * 64)) - 1; rng = random.Random(2027)
class Vec:
    """W*64 simulation patterns of one net as one integer; a constant is the int 0 or 1"""
    __slots__ = ('v',)
    def __init__(s, v): s.v = v
class NPB:
    def NOT(s, a): return (1 - a) if isinstance(a, int) else Vec(a.v ^ MASK)
    def AND(s, a, b):
        if isinstance(a, int): return b if a else 0
        if isinstance(b, int): return a if b else 0
        return Vec(a.v & b.v)
    def OR(s, a, b):
        if isinstance(a, int): return 1 if a else b
        if isinstance(b, int): return 1 if b else a
        return Vec(a.v | b.v)
    def XOR(s, a, b):
        if isinstance(a, int): return s.NOT(b) if a else b
        if isinstance(b, int): return s.NOT(a) if b else a
        return Vec(a.v ^ b.v)
    def ite(s, c, t, e):
        if isinstance(c, int): return t if c else e
        if isinstance(t, int) and isinstance(e, int): return t if t == e else (c if t else Vec(c.v ^ MASK))
        return s.OR(s.AND(c, t), s.AND(s.NOT(c), e))
NB = NPB(); dp = N.depth()
order = sorted(N.lc, key=lambda n: max(dp[N.cells[n]['ports'][o][0]] for o in LOUT if o in N.cells[n]['ports']))
regs = sorted(n for n, c in N.cells.items() if c['type'] == 'dffeas')
qnet = {n: N.cells[n]['ports']['q'][0] for n in regs}; regof = {q: n for n, q in qnet.items()}
clk = {n: N.res(N.cells[n]['ports']['clk'][0]) for n in regs if 'clk' in N.cells[n]['ports']}
E = set(n for n in regs if n in clk and 'd' in N.cells[n]['ports'] and not any(p in N.cells[n]['ports'] for p in ('prn', 'aload'))
        and N.cells[n]['params'].get('power_up', 'low') == 'low')
src = set()
for n in list(N.lc) + regs:
    for p, ss in N.cells[n]['ports'].items():
        if p in LOUT or p == 'q': continue
        for x in ss:
            b = N.res(x)[0]
            if b not in N.drv and b not in CONST: src.add(b)
free = sorted(src - set(qnet.values()))
P = set()
for n in N.lc:
    rs = set()
    for p, ss in N.cells[n]['ports'].items():
        if p in LOUT: continue
        b = N.res(ss[0])[0]
        if b in regof: rs.add(regof[b])
        elif b in N.drv:
            for p2, s2 in N.cells[N.drv[b][0]]['ports'].items():
                if p2 in LOUT: continue
                b2 = N.res(s2[0])[0]
                if b2 in regof: rs.add(regof[b2])
    rs = sorted(r for r in rs if r in E)
    if len(rs) > 24: continue
    for a, b in itertools.combinations(rs, 2):
        if clk[a] == clk[b]: P.add((a, b))
print('registers %d, candidate pairs %d' % (len(regs), len(P))); sys.stdout.flush()
def ns_of(n, get, B, q):
    Pt = N.cells[n]['ports']; ns = get(Pt['d'][0])
    if 'sload' in Pt: ns = B.ite(get(Pt['sload'][0]), get(Pt['asdata'][0]) if 'asdata' in Pt else 0, ns)
    if 'sclr' in Pt: ns = B.AND(B.NOT(get(Pt['sclr'][0])), ns)
    if 'ena' in Pt: ns = B.ite(get(Pt['ena'][0]), ns, q)
    return ns
def sim_round(half):
    """one round of W*64 random states in which every pair of P holds; the pairs whose next values are both 1 in one"""
    partners = collections.defaultdict(list)
    for a, b in sorted(P): partners[a].append(b); partners[b].append(a)
    val = {'gnd': 0, 'vcc': 1, "1'b0": 0, "1'b1": 1}
    for b in free: val[b] = Vec(rng.getrandbits(W * 64))
    cur = {}; rr = list(regs); rng.shuffle(rr)
    for n in rr:
        v = rng.getrandbits(W * 64)
        if half: v &= rng.getrandbits(W * 64)
        for m in partners.get(n, ()):
            if m in cur: v &= ~cur[m]
        cur[n] = v & MASK
    for n in regs: val[qnet[n]] = Vec(cur[n])
    def get(s):
        b, inv = N.res(s); v = val[b]
        return NB.NOT(v) if inv else v
    for n in order:
        c = N.cells[n]; Pt = c['ports']
        for o, f in cell_fn(NB, c, lambda p: get(Pt[p][0]) if p in Pt else None).items(): val[Pt[o][0]] = f
    nxt = {}
    def nv(n):
        if n not in nxt:
            x = ns_of(n, get, NB, Vec(cur[n]))
            nxt[n] = (MASK if x else 0) if isinstance(x, int) else x.v
        return nxt[n]
    return [pr for pr in P if nv(pr[0]) & nv(pr[1])]
PL = []; PART = {}
def exact(i):
    """the pairs of PL[i::WORKERS] that are proven for this sweep"""
    good = []; st = collections.Counter()
    for x, y in PL[i::WORKERS]:
        B = BDD(LIM); fn = {}; vid = {}; vnet = []
        def base(b0):
            stack = [b0]
            while stack:
                b = stack[-1]
                if b in fn: stack.pop(); continue
                if b in CONST: fn[b] = CONST[b]; stack.pop(); continue
                d = N.drv.get(b)
                if d is None:
                    vid[b] = len(vnet); vnet.append(b); fn[b] = B.var(vid[b]); stack.pop(); continue
                cc = N.cells[d[0]]; need = []
                for p, ss in cc['ports'].items():
                    if p in LOUT: continue
                    bb = N.res(ss[0])[0]
                    if bb not in fn: need.append(bb)
                if need: stack.extend(need); continue
                def I(p):
                    if p not in cc['ports']: return None
                    bb, ii = N.res(cc['ports'][p][0]); f = fn[bb]
                    return B.NOT(f) if ii else f
                for o, f in cell_fn(B, cc, I).items(): fn[cc['ports'][o][0]] = f
                stack.pop()
            return fn[b0]
        def get(s):
            b, i2 = N.res(s); f = base(b)
            return B.NOT(f) if i2 else f
        try:
            f = B.AND(ns_of(x, get, B, base(qnet[x])), ns_of(y, get, B, base(qnet[y])))
            if f != 0:
                sup = set(); seen = set(); stack = [f]
                while stack:
                    u = stack.pop()
                    if u < 2 or u in seen: continue
                    seen.add(u); v, lo, hi = B.n[u]; sup.add(v); stack.append(lo); stack.append(hi)
                rs = sorted(regof[vnet[v]] for v in sup if vnet[v] in regof and clk.get(regof[vnet[v]]) == clk[x]); rset = set(rs)
                for a in rs:
                    for b in sorted(PART.get(a, ())):
                        if b > a and b in rset:
                            f = B.AND(f, B.NOT(B.AND(B.var(vid[qnet[a]]), B.var(vid[qnet[b]]))))
                            if f == 0: break
                    if f == 0: break
            if f == 0: good.append((x, y)); st['proven'] += 1
            else: st['both can be 1'] += 1
        except (Over, RecursionError): st['over the limit'] += 1
        B.free()
    return good, dict(st)
t0 = time.time(); quiet = 0; rounds = 0; refuted = None
while quiet < 5 and rounds < 300:
    out = sim_round(rounds % 2 == 1); rounds += 1
    if out and refuted is None: refuted = min(out)      # a pair with a counterexample: kept for mutants.py
    if out: P.difference_update(out); quiet = 0
    else: quiet += 1
print('simulation: %d rounds, %d pairs left, %.0fs' % (rounds, len(P), time.time() - t0)); sys.stdout.flush()
sweep = 0
while True:
    PL = sorted(P); PART = collections.defaultdict(set)
    for a, b in PL: PART[a].add(b); PART[b].add(a)
    with multiprocessing.get_context('fork').Pool(WORKERS) as pool: res = pool.map(exact, range(WORKERS))
    good = set(p for g, _ in res for p in g); st = collections.Counter()
    for _, s in res: st.update(s)
    sweep += 1
    if sweep <= 3 or len(good) == len(P) or sweep % 10 == 0:
        print('exact sweep %d: %s, %.0fs' % (sweep, dict(sorted(st.items())), time.time() - t0)); sys.stdout.flush()
    if len(good) == len(P): break
    P = good
print('PROVEN: %d pairs of %d registers are never 1 together from power-up on (inductive: sweep %d removed none)' % (len(P), len(set(x for p in P for x in p)), sweep))
pickle.dump(sorted(tuple(sorted((qnet[a], qnet[b]))) for a, b in P), open(OUT, 'wb'))
if refuted: pickle.dump(tuple(sorted((qnet[refuted[0]], qnet[refuted[1]]))), open(OUT + '.refuted', 'wb'))
