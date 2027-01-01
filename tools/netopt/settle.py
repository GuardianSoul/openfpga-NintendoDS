#!/usr/bin/env python3
"""settle.py RTL.pkl EXC.txt PAIRS.pkl OUT.pkl [ZEROS [GONE.txt]]: for the launch registers of a two-clock path within one clock
(set_multicycle_path -setup 2, launch and capture register on the same clock), the registers that tell when they are
settled.

Such a path may take two clocks. A launch register that changed at the last clock edge is still settling at this
one; one that did not change has had its two clocks. A register g with value v is a witness for launch register L
when, in every state, "L may change at this edge" and "g may be v after this edge" cannot both hold: then g = v at
a capture edge says L did not change at the edge before, so its paths are settled. xrob.py leaves out the states
with a witness at that value: nothing is settling there, and the equivalence proofs cover settled values.

Candidates come from random states (cheap: a register that is v after an edge at which a launch register changed
is no witness); each one left is then proven for every launch register of its constraint, on the RTL synthesis's
netlist, with BDDs over the register outputs and free nets (memory and DSP outputs, pins, registers of other
clocks) before the edge:
- "L may change": its next value, ena ? (sclr ? 0 : sload ? asdata : d) : q, is not known equal to q.
- "g may be v after the edge": g's next value is not known to be the other value.
- logic starts as free variables (that can only add cases): every net a logic cell drives, and in a second try
  the nets whose logic reads none of the registers g's next value depends on, a register of their state machines
  or L. While the proof fails on such variables the cells behind them are evaluated instead; what still fails
  after that is no witness; what goes over the size limit is given to a SAT solver with every cell evaluated.
- states that cannot occur are left out, by two kinds of invariant from power-up on: the pairs of registers PAIRS
  proves never 1 together (pairs.py, pairscheck.py), and the state machines proven here to have at most one state
  at a time. Quartus names a state machine's registers PREFIX.STATE and stores the reset state inverted; a group
  of such registers of one clock (all power up 0, one asynchronous clear or none for all) is taken as "at most
  one of: r0 = 0, r = 1 for every other r" when every clock edge keeps that, whatever the rest of the design
  does (it holds at power-up and after the clear: all 0); r0 is whichever member makes that true, or none. Where the
  proof of all pairs of states in one piece goes over the size limit, each pair is proven by itself: together they say
  the same. (NDSPlay082's first fit, #4505: the fabric's state machine was given up at the limit without a word, 7 of
  the fabric's 8 witnesses went with it, 856 pins failed in xrob.py instead of 18, and restore.py put back far too much.)
  A pair that is over the limit too goes to the SAT solver. (150d1cac9: one of the fabric's 28 pairs, S_FR with S_WAIT, was; again
  its machine was given up, and firstedge.py had 1,201 places to prove one by one for want of its witnesses.)
An asynchronous clear changes a register without a clock edge: L may have one only when g has the same one and
v = 1 (the clear closes the witness with it), and g may have one only when v = 1. Registers with a preset or an
asynchronous load, or that power up 1, are not used.

OUT: {launch register output net: [(witness output net, v), ...]}; the log lists each constraint's witnesses and
the state machines they rest on. NETOPT_SETTLE_DROP=NAME leaves out the state machines whose prefix ends in NAME
(for a mutant: the witnesses that rest on one must go)."""
import sys, os, re, pickle, collections, time, random
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.setrecursionlimit(1000000)
import xrob
from nl import BDD, Over, CONST, LOUT, cell_fn
from aigcec import AIG, cec

class NoX:
    """no launch point is unknown: plain next-state functions"""
    @staticmethod
    def unknown(S, b, sig): return False

class Abs(xrob.Eval):
    """a net a logic cell drives is one free variable when its logic reads no launch point of keep (keep None: every
    such net), unless nocut names its logic. nocut None: no free variables"""
    def __init__(self, S, B, keep, nocut):
        xrob.Eval.__init__(self, S, NoX, None, B, {}, set(), set(), False); self.keep = keep; self.open = nocut
    def net(self, net):
        b = self.N.res(net)[0]
        if self.open is not None and b not in CONST and b in self.N.drv and b not in self.m:
            h, ls = self.S.cone(b)
            if h not in self.open and (self.keep is None or not (ls & self.keep)): self.m[b] = self.var('H:' + h)
        return xrob.Eval.net(self, net)

def port(S, cell, p):
    """the net on an asynchronous port, None when it is not connected or tied off"""
    ss = S.N.cells[cell]['ports'].get(p)
    if not ss: return None
    b, inv = S.N.res(ss[0])
    return None if b in CONST else (b, inv)

W = 64; MASK = (1 << (W * 64)) - 1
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
        return s.OR(s.AND(c, t), s.AND(s.NOT(c), e))
NB = NPB()
def bits(x): return (MASK if x else 0) if isinstance(x, int) else x.v

def main(argv):
    rtlp, excp, pairp, outp = argv[1:5]; zeros = xrob.readzeros(argv[5] if len(argv) > 5 else None); t0 = time.time()
    LIM = int(os.environ.get('NETOPT_SETTLE_LIMIT', '500000')); DROP = os.environ.get('NETOPT_SETTLE_DROP'); ROUNDS = 40
    TRACE = os.environ.get('NETOPT_SETTLE_TRACE')
    R = xrob.Side(rtlp, zeros); N = R.N; RU = xrob.Rules(excp, (R,)); rng = random.Random(2027)
    pairs = pickle.load(open(pairp, 'rb')) if pairp not in ('', '-') else []
    pmap = collections.defaultdict(set)
    for a, b in pairs: pmap[a].add(b); pmap[b].add(a)
    regs = {c['ports']['q'][0]: n for n, c in N.cells.items() if c['type'] == 'dffeas'}
    # launch registers that are not in this netlist any more: the constraints name what the RTL synthesis left, and merging nets that are always equal
    # (seed letter j) can leave a register without a reader. Only what samecheck.py lists, and only if the netlist has nothing of that name
    took = {l.strip() for l in open(argv[6])} if len(argv) > 6 and argv[6] != '-' else set()
    took = {q for q in took if q not in regs and q not in N.drv and q not in R.drvany and q not in N.asink and not N.rd.get(q)}
    def clock(q): return R.ck(N.cells[regs[q]], 'clk')
    def usable(q):
        return (q in regs and R.launch(q)[0] == 'reg' and port(R, regs[q], 'prn') is None and port(R, regs[q], 'aload') is None
                and N.cells[regs[q]]['params'].get('power_up', 'low') == 'low')
    def nextv(e, q): return xrob.whole(e, R, regs[q])
    def maychange(e, q):
        w1, w0 = nextv(e, q); v = e.var(q)[0]; B = e.B
        return B.NOT(B.OR(B.AND(w1, v), B.AND(w0, B.NOT(v))))
    def prove(build, keep=None):
        """is build(evaluator) the constant 0? Logic starts as free variables (that can only add cases): every net,
        or with keep the nets whose logic reads none of those launch points. While the proof fails on such
        variables, the cells behind them are evaluated instead: first those the failing condition needs at one
        value (a condition that must hold), else all it names"""
        nocut = set(); why[0] = 'rounds'
        for it in range(ROUNDS):
            e = Abs(R, BDD(LIM), keep, nocut); B = e.B
            try:
                f = build(e)
                if f == 0: B.free(); return True
                names = {v: n for n, v in e.vid.items()}; cut = [(v, names[v][2:]) for v in xrob.support(B, f) if names[v][:2] == 'H:']
                need = {h for v, h in cut if B.AND(f, B.var(v)) == 0 or B.AND(f, B.NOT(B.var(v))) == 0}
            except Over: B.free(); why[0] = 'limit'; return False
            B.free()
            if not cut: why[0] = 'state'; return False
            nocut |= need or {h for v, h in cut}
        return False
    why = [None]                                                      # why the last proof failed: a state, the size limit, or too many rounds

    # ---- state machines with at most one state at a time
    by = collections.defaultdict(list)
    for q in sorted(regs):
        m = re.match(r'^(.*)\.[A-Za-z_][A-Za-z0-9_]*$', q)
        if m and usable(q): by[(m.group(1), clock(q))].append(q)
    onehot = {}; mate = {}
    def active(e, q, r0): x = e.var(q); return x[1] if q == r0 else x[0]      # the state's literal: r0 is stored inverted
    def atmost(e, G, r0):
        B = e.B; f = 1
        for i, a in enumerate(G):
            for b in G[i + 1:]: f = B.AND(f, B.NOT(B.AND(active(e, a, r0), active(e, b, r0))))
        return f
    dp = N.depth(); order = sorted(N.lc, key=lambda n: max(dp[N.cells[n]['ports'][o][0]] for o in LOUT if o in N.cells[n]['ports']))
    def breaks(G, r0):
        """random states with at most one state of G, one clock edge from each: does one lead to two? (then r0 is ruled out for good)"""
        cone = set(); stk = [N.res(x)[0] for q in G for p, ss in N.cells[regs[q]]['ports'].items() if p != 'q' for x in ss]
        while stk:
            d = N.drv.get(stk.pop())
            if d is None or d[0] in cone: continue
            cone.add(d[0]); stk.extend(N.res(x)[0] for p, ss in N.cells[d[0]]['ports'].items() if p not in LOUT for x in ss)
        L = [n for n in order if n in cone]; full = 4096; ones = (1 << full) - 1
        for density in (2, 1, 3, 2):
            val = {}
            for q in G: val[q] = 0
            for i in range(full):
                k = rng.randrange(len(G) + 1)
                if k < len(G): val[G[k]] |= 1 << i
            if r0 is not None: val[r0] ^= ones
            def get(x):
                b, inv = N.res(x)
                if b in CONST: v = ones if CONST[b] else 0
                else:
                    v = val.get(b)
                    if v is None:
                        v = rng.getrandbits(full)
                        if R.launch(b)[0] == 'zero': v = 0
                        elif density == 1: v &= rng.getrandbits(full)
                        elif density == 3: v |= rng.getrandbits(full)
                        val[b] = v
                return v ^ ones if inv else v
            for n in L:
                P = N.cells[n]['ports']
                for o, f in cell_fn(NB, N.cells[n], lambda p: Vec(get(P[p][0])) if p in P else None).items(): val[P[o][0]] = bits(f) & ones
            once = two = 0
            for q in G:
                P = N.cells[regs[q]]['ports']; v = get(P['d'][0]) if 'd' in P else 0
                if 'sload' in P: x = get(P['sload'][0]); v = x & (get(P['asdata'][0]) if 'asdata' in P else 0) | ~x & v
                if 'sclr' in P: v &= ~get(P['sclr'][0])
                if 'ena' in P: x = get(P['ena'][0]); v = x & v | ~x & val[q]
                a = (v if q != r0 else ~v) & ones; two |= once & a; once |= a
            if two: return True
        return False
    def bypairs(G):
        """the states of G two by two: [r0] when no two of them can both be active after an edge, None when that is not proven"""
        def one(r0, a, b):
            def build(e):
                B = e.B; na, nb = nextv(e, a), nextv(e, b)
                return B.AND(B.AND(atmost(e, G, r0), B.NOT(na[1] if a != r0 else na[0])), B.NOT(nb[1] if b != r0 else nb[0]))
            lim = False
            for keep in (None, set(G)):
                if prove(build, keep): return True
                lim |= why[0] == 'limit'
            if not lim: return False
            nsat[0] += 1; e = Abs(R, AIG(), None, None); f = build(e); ok = f == 0 or cec(e.B, f, 0, 120) is True; nsat[1] += ok      # every cell evaluated
            return ok
        for r0 in G + [None]:
            if not breaks(G, r0) and all(one(r0, a, b) for i, a in enumerate(G) for b in G[i + 1:]): return [r0]
        return None
    ngroups = 0; two = []; nsat = [0, 0]                              # proofs over the size limit, and those of them the SAT solver made
    for (pre, ck), G in sorted(by.items()):
        if len(G) < 2 or len(G) > 40 or len({port(R, regs[q], 'clrn') for q in G}) != 1: continue
        ngroups += 1
        if DROP and pre.endswith(DROP): print('state machine %s: left out (NETOPT_SETTLE_DROP)' % xrob.short(pre)); continue
        found = []
        def build(e):
            B = e.B; nx = {q: nextv(e, q) for q in G}; best = None
            for r0 in G + [None]:
                H = atmost(e, G, r0); f = 0
                may = {q: B.NOT(nx[q][1] if q != r0 else nx[q][0]) for q in G}         # the state may be active after the edge
                for i, a in enumerate(G):
                    for b in G[i + 1:]: f = B.OR(f, B.AND(H, B.AND(may[a], may[b])))
                if f == 0: found.append(r0); return 0
                if best is None or len(xrob.support(B, f)) < len(xrob.support(B, best)): best = f
            return best
        ok = prove(build, set(G)); lim = why[0] == 'limit' and not ok
        if not ok: ok = prove(build); lim |= why[0] == 'limit' and not ok
        if not ok and lim:                                            # too large in one piece
            t1 = time.time(); r = bypairs(G); ok = r is not None; found += r or []; two.append(pre)
            print('state machine %s: too large in one piece, its %d states two by two: %s; %.0fs' % (xrob.short(pre), len(G), 'at most one at a time' if ok else 'not proven', time.time() - t1), flush=True)
        if ok:
            onehot[pre] = (G, found[-1])
            for q in G: mate[q] = pre
    print('state machines with at most one state at a time: %d of %d groups of registers named PREFIX.STATE, %d of the groups two by two; %.0fs' % (len(onehot), ngroups, len(two), time.time() - t0), flush=True)

    # ---- random states that keep those invariants, and one clock edge from each
    src = set()
    for n, c in N.cells.items():
        if c['type'] != 'dffeas' and n not in N.lc: continue
        for p, ss in c['ports'].items():
            if p in LOUT or p == 'q': continue
            for x in ss:
                b = N.res(x)[0]
                if b not in N.drv and b not in CONST: src.add(b)
    free = sorted(src - set(regs))
    def sim(density):
        """(changes, next value) of every register, as bit patterns over W*64 random states"""
        def rnd():
            v = rng.getrandbits(W * 64)
            if density < 0.4: v &= rng.getrandbits(W * 64)
            if density > 0.6: v |= rng.getrandbits(W * 64)
            return v
        val = {b: Vec(rnd()) for b in free}; cur = {}
        for pre, (G, r0) in onehot.items():
            left = MASK; gs = list(G); rng.shuffle(gs)
            for q in gs:
                a = rnd() & left; left &= ~a; cur[q] = (a ^ MASK) if q == r0 else a
        qs = [q for q in regs if q not in cur]; rng.shuffle(qs)
        for q in qs:
            if R.launch(q)[0] == 'zero': cur[q] = 0; continue
            v = rnd()
            for m in pmap.get(q, ()):
                if m in cur: v &= ~cur[m]
            cur[q] = v & MASK
        for q in regs: val[q] = Vec(cur[q])
        def get(s):
            b, inv = N.res(s)
            v = CONST[b] if b in CONST else val[b]
            return NB.NOT(v) if inv else v
        for n in order:
            c = N.cells[n]; Pt = c['ports']
            for o, f in cell_fn(NB, c, lambda p: get(Pt[p][0]) if p in Pt else None).items(): val[N.res(Pt[o][0])[0]] = f
        nxt = {}
        for q, n in regs.items():
            Pt = N.cells[n]['ports']; ns = get(Pt['d'][0]) if 'd' in Pt else 0
            if 'sload' in Pt: ns = NB.ite(get(Pt['sload'][0]), get(Pt['asdata'][0]) if 'asdata' in Pt else 0, ns)
            if 'sclr' in Pt: ns = NB.AND(NB.NOT(get(Pt['sclr'][0])), ns)
            if 'ena' in Pt: ns = NB.ite(get(Pt['ena'][0]), ns, Vec(cur[q]))
            nxt[q] = bits(ns)
        return cur, nxt
    sims = [sim(d) for d in (0.5, 0.25, 0.5, 0.75)]
    print('random states: %d rounds of %d; %.0fs' % (len(sims), W * 64, time.time() - t0), flush=True)

    def care(e, f, keep):
        B = e.B
        if f == 0: return f
        for pre in sorted({mate[q] for q in keep if q in mate}):
            G, r0 = onehot[pre]; f = B.AND(f, atmost(e, G, r0))
            if f == 0: return 0
        if pmap:
            names = {v: n for n, v in e.vid.items()}; sup = {names[v] for v in xrob.support(B, f)}
            for a in sup:
                for b in pmap.get(a, ()):
                    if a < b and b in sup:
                        f = B.AND(f, B.NOT(B.AND(e.var(a)[0], e.var(b)[0])))
                        if f == 0: return 0
        return f
    supm = {}
    def sup(g):
        """the launch points g's next value depends on, with the other registers of their state machines"""
        if g not in supm:
            e = Abs(R, BDD(LIM), None, None)
            try:
                x1, x0 = nextv(e, g); names = {v: n for n, v in e.vid.items()}
                s = {names[v] for v in xrob.support(e.B, x1) | xrob.support(e.B, x0)} | {g}
                for q in list(s):
                    if q in mate: s |= set(onehot[mate[q]][0])
                supm[g] = s
            except Over:                                              # too large as a function: all that its logic is wired to, which can only be more.
                s = {g}                                               # (test only chooses with it what starts as a free variable: the proof is the same)
                for p, ss in N.cells[regs[g]]['ports'].items():
                    if p in ('q', 'clk') or p in xrob.ASYNC_PORTS['dffeas']: continue
                    for x in ss: s |= R.cone(x)[1]
                for q in list(s):
                    if q in mate: s |= set(onehot[mate[q]][0])
                supm[g] = s
                print('  %s: too large as a function, its registers taken from the wiring: %d' % (xrob.short(g)[-40:], len(s)))
            e.B.free()
        return supm[g]
    def test(q, g, v):
        s = sup(g)
        keep = s | {q}
        if q in mate: keep |= set(onehot[mate[q]][0])
        def build(e):
            x1, x0 = nextv(e, g); return care(e, e.B.AND(maychange(e, q), e.B.NOT(x0 if v else x1)), keep)
        if prove(build): return True
        lim = why[0] == 'limit'
        if prove(build, keep): return True
        return (lim or why[0] == 'limit') and bysat(q, g, v, keep)
    def bysat(q, g, v, keep):
        """the same condition with every cell evaluated (no free variables), for ABC's SAT solver: where the BDDs go over their size limit"""
        nsat[0] += 1; e = Abs(R, AIG(), None, None); B = e.B; x1, x0 = nextv(e, g)
        f = B.AND(maychange(e, q), B.NOT(x0 if v else x1))
        for pre in sorted({mate[r] for r in keep if r in mate}): f = B.AND(f, atmost(e, *onehot[pre]))
        for a in [n for n in e.vid if n in pmap]:
            for b in pmap[a]:
                if a < b and b in e.vid: f = B.AND(f, B.NOT(B.AND(e.var(a)[0], e.var(b)[0])))
        ok = f == 0 or cec(B, f, 0, 120) is True; nsat[1] += ok
        return ok

    out = collections.defaultdict(list); nw = 0; used = set()
    for x in RU.exc:
        if x['kind'] != 'multicycle_path' or x['opts'] != ['-setup', '2'] or not x['fnode'] or not x['tnode'] or x['fclk'] or x['tclk']: continue
        L = sorted(q for q in x['fnode'] if usable(q)); lost = [q for q in x['fnode'] if not usable(q) and q not in took]
        if lost: print('constraint %d: %d of its %d launch points are not plain registers: no witness' % (x['id'], len(lost), len(x['fnode']))); continue
        if len(L) != len(x['fnode']): print('constraint %d: %d of its %d launch registers are not in this netlist any more: nothing starts there' % (x['id'], len(x['fnode']) - len(L), len(x['fnode'])))
        cks = {clock(q) for q in L}
        if len(cks) != 1: print('constraint %d: launch registers of %d clocks: no witness' % (x['id'], len(cks))); continue
        ck = cks.pop(); Ls = set(L)
        # candidates: registers of that clock that some capture registers read, and that no random state rules out
        cnt = collections.Counter(); T = [q for q in x['tnode'] if q in regs and clock(q) == ck]
        for q in T:
            seen = set()
            for p, ss in N.cells[regs[q]]['ports'].items():
                if p in ('q', 'clk') or p in xrob.ASYNC_PORTS['dffeas']: continue
                for s in ss: seen |= R.cone(s)[1]
            cnt.update(seen)
        cand = [q for q, n in cnt.most_common() if n >= 4 and q not in Ls and usable(q) and clock(q) == ck]
        chg = []
        for cur, nxt in sims:
            c = 0
            for q in L: c |= cur[q] ^ nxt[q]
            chg.append(c)
        alive = []
        for g in cand:
            for v in (1, 0):
                if v == 0 and port(R, regs[g], 'clrn') is not None: continue
                if all((c & (nxt[g] if v else nxt[g] ^ MASK)) == 0 for c, (cur, nxt) in zip(chg, sims)): alive.append((g, v))
        nsim = len(alive)
        if TRACE: print('  left by the random states: ' + ', '.join('%s=%d' % (xrob.short(g)[-40:], v) for g, v in alive))
        for q in L:
            if not alive: break
            lclr = port(R, regs[q], 'clrn')
            if lclr is not None: alive = [(g, v) for g, v in alive if v == 1 and port(R, regs[g], 'clrn') == lclr]
            keep = [(g, v) for g, v in alive if test(q, g, v)]
            if TRACE and len(keep) != len(alive): print('  %s rules out: %s' % (xrob.short(q)[-40:], ', '.join('%s=%d' % (xrob.short(g)[-40:], v) for g, v in alive if (g, v) not in keep)))
            alive = keep
        for q in L: out[q] += alive
        nw += len(alive)
        print('constraint %d (%s): %d launch registers, %d capture registers, %d candidates, %d left by the random states, %d witnesses; %.0fs' % (
            x['id'], ' '.join(x['opts']), len(L), len(T), len(cand), nsim, len(alive), time.time() - t0), flush=True)
        for g, v in alive:
            ms = sorted({mate[r] for r in sup(g) | Ls if r in mate}); used |= set(ms)
            print('    %s = %d%s' % (xrob.short(g), v, ('   (state machines: ' + ', '.join(xrob.short(m) for m in ms) + ')') if ms else ''))
    if nsat[0]: print('over the size limit as BDDs: %d proofs, %d of them made by the SAT solver' % tuple(nsat))
    for pre in sorted(used):
        G, r0 = onehot[pre]; print('state machine %s: %d registers, at most one state at a time%s' % (xrob.short(pre), len(G), '' if r0 is None else ', %s stored inverted' % r0.split('.')[-1]))
    pickle.dump({q: sorted(set(w)) for q, w in out.items()}, open(outp, 'wb'))
    print('settle: %d launch registers with a witness, %d witnesses, %d state machines and %d pairs of registers never 1 together; %.0fs  RESULT PASS' % (
        sum(1 for w in out.values() if w), nw, len(onehot), len(pairs), time.time() - t0))

if __name__ == '__main__': main(sys.argv)
