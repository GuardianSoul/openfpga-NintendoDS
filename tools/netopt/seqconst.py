#!/usr/bin/env python3
"""seqconst.py NETLIST.pkl OUT.pkl [PROTECTED.txt [KNOWN.txt]]: registers that are 0 from power-up on, whatever the inputs do.
C starts as every register that powers up low (none with a preset, none that drives a pin, none named in
PROTECTED.txt: the registers the source asks to keep), with their outputs at 0; every other source (registers outside C,
RAM, DSP and pin values) is a free variable. Every net's function is a BDD over those variables, and a logic cell whose
functions take more than CUT new nodes becomes a free variable itself (a cut: it can then only take more values than in
the netlist, never fewer). A register whose next value is not the constant 0 leaves C: its output becomes a free
variable, and only the cells that read a net whose function changed are computed again. A cut stays a cut. When nothing
changes any more, C is an inductive invariant: all 0 at power-up, and 0 after any clock edge if 0 before it.
Once WORK cell evaluations are done, every cell that would be computed again is cut at once, which ends the run soon
with a smaller, still sound C (a count, not a clock: the same netlist in gives the same result out).
KNOWN.txt names registers an earlier, longer search found (one a line). They are only a guess here: those that are in
the netlist and may be in C join what the cuts have left.
Last, the exact functions without cuts, as seqcheck.py builds them, over and over until none leaves: a register whose
next value is not 0 with C at 0, or whose BDD is over EXACT nodes, leaves. That sweep alone makes the result inductive,
whatever the guess was; seqcheck.py proves it independently."""
import sys, os, pickle, collections, time, heapq
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, BDD, Over, cell_fn, LOUT, CONST
PKL, OUT = sys.argv[1], sys.argv[2]
CUT = int(os.environ.get('NETOPT_ZCUT', 300)); WORK = int(os.environ.get('NETOPT_ZWORK', 1500000))
EXACT = int(os.environ.get('NETOPT_ZEXACT', 200000)); FULL = 3000000
t0 = time.time(); N = NL(PKL)
def say(*a): print(*a, '%.0fs' % (time.time() - t0)); sys.stdout.flush()
regs = sorted(n for n, c in N.cells.items() if c['type'] == 'dffeas')
qnet = {n: N.cells[n]['ports']['q'][0] for n in regs}
def gname(t):
    k = t.rfind('|'); return (t[:k].replace('[', '_').replace(']', '') + t[k:]) if k > 0 else t
PROT = set(l.strip() for l in open(sys.argv[3]) if l.strip()) if len(sys.argv) > 3 else set()
C = set(n for n in regs if 'd' in N.cells[n]['ports'] and not any(p in N.cells[n]['ports'] for p in ('prn', 'aload'))
        and N.cells[n]['params'].get('power_up', 'low') == 'low' and qnet[n] not in N.asink
        and qnet[n] not in PROT and gname(qnet[n]) not in PROT)
CAND = set(C); KNOWN = [l.strip() for l in open(sys.argv[4]) if l.strip()] if len(sys.argv) > 4 else []
RP = ('d', 'sload', 'asdata', 'sclr', 'ena')
# each logic cell's inputs and place in topological order; each net's variable number (depth first from the registers,
# so that nets of one cone are close in the variable order)
cin = {n: {p: N.res(ss[0]) for p, ss in N.cells[n]['ports'].items() if p not in LOUT} for n in N.lc}
rin = {n: {p: N.res(N.cells[n]['ports'][p][0]) for p in RP if p in N.cells[n]['ports']} for n in regs}
rank = {}; num = {}
def visit(b0):
    st = [b0]
    while st:
        b = st[-1]
        if b in num or b in CONST: st.pop(); continue
        d = N.drv.get(b)
        if d is not None:
            need = [x for x, i in cin[d[0]].values() if x not in num and x not in CONST]
            if need: st.extend(reversed(need)); continue
            if d[0] not in rank: rank[d[0]] = len(rank)
        num[b] = len(num); st.pop()
for n in regs:
    for p in RP:
        if p in rin[n]: visit(rin[n][p][0])
    visit(qnet[n])
cells = sorted(rank, key=rank.get)                 # only logic some register's next value depends on
crd = collections.defaultdict(list); rrd = collections.defaultdict(list)
for n in cells:
    for b in sorted(set(b for b, i in cin[n].values())): crd[b].append(rank[n])
for n in regs:
    if n in C:
        for b in sorted(set(b for b, i in rin[n].values())): rrd[b].append(n)
# ---- functions with cuts
B = BDD(); fn = {}; cut = set(); st = collections.Counter()
def nexts(B, n, val):
    P = rin[n]; ns = val(P['d'])
    if 'sload' in P: ns = B.ite(val(P['sload']), val(P['asdata']) if 'asdata' in P else 0, ns)
    if 'sclr' in P: ns = B.AND(B.NOT(val(P['sclr'])), ns)
    if 'ena' in P: ns = B.ite(val(P['ena']), ns, 0)
    return ns
def val(bi):
    b, i = bi
    if b in CONST: return CONST[b] ^ (1 if i else 0)
    f = fn[b]; return B.NOT(f) if i else f
def bound(k):
    B.limit = len(B.n) + k; B.mlimit = len(B.memo) + 10 * k
def evaluate(n):
    """n's outputs from its inputs; the nets whose function changed"""
    P = N.cells[n]['ports']; outs = [P[o][0] for o in LOUT if o in P]; r = None
    if n not in cut:
        st['evaluations'] += 1
        if st['evaluations'] <= WORK:
            bound(CUT)
            try: r = cell_fn(B, dict(N.cells[n]), lambda p: val(cin[n][p]) if p in cin[n] else None)
            except Over: st['cut: size'] += 1
        else: st['cut: work'] += 1
    ch = []
    if r is None:
        cut.add(n); B.limit = B.mlimit = 1 << 60
        for x in outs:
            if x in num:
                f = B.var(num[x])
                if fn.get(x) != f: fn[x] = f; ch.append(x)
        return ch
    for o in LOUT:
        if o in P:
            x = P[o][0]
            if fn.get(x) != r[o]: fn[x] = r[o]; ch.append(x)
    return ch
def start():
    """every function anew, from C and the cuts there are"""
    global B
    B.free(); B = BDD(1 << 60); fn.clear()
    qC = set(qnet[n] for n in C)
    for b in num:
        if b not in N.drv: fn[b] = 0 if b in qC else B.var(num[b])
    for n in cells: evaluate(n)
def fixpoint(todo):
    rnd = 0
    while todo:
        out = []; rnd += 1
        for n in sorted(todo):
            if n not in C: continue
            bound(20 * CUT)
            try: z = nexts(B, n, val) == 0
            except Over: z = False; st['register: size'] += 1
            if not z: out.append(n)
        C.difference_update(out); todo = set()
        if not out: break
        if len(B.n) > FULL:
            start(); st['restarts'] += 1; todo = set(C); continue
        B.limit = B.mlimit = 1 << 60; h = []; inh = set()
        def push(b):
            for k in crd.get(b, ()):
                if k not in inh and cells[k] not in cut: inh.add(k); heapq.heappush(h, k)
            todo.update(rrd.get(b, ()))
        for n in out: q = qnet[n]; fn[q] = B.var(num[q]); push(q)
        while h:
            k = heapq.heappop(h); inh.discard(k)
            for x in evaluate(cells[k]): push(x)
        if rnd % 10 == 0 or rnd < 6: say('  round %d: %d left, now %d; %s, %d nodes' % (rnd, len(out), len(C), dict(st), len(B.n)))
    say('fixpoint: %d rounds, %d registers still 0; %s' % (rnd, len(C), dict(st)))
def exact():
    """registers of C whose exact next-state function, without cuts, is over the limit or not 0"""
    out = []; qC = set(qnet[n] for n in C); E = BDD(EXACT); f = {}; vn = {}     # variables in the order met, as in seqcheck.py
    def base(b0):
        s = [b0]
        while s:
            b = s[-1]
            if b in f: s.pop(); continue
            if b in CONST: f[b] = CONST[b]; s.pop(); continue
            if b in qC: f[b] = 0; s.pop(); continue
            d = N.drv.get(b)
            if d is None: f[b] = E.var(vn.setdefault(b, len(vn))); s.pop(); continue
            I = cin[d[0]]; need = [x for x, i in I.values() if x not in f]
            if need: s.extend(need); continue
            for o, r in cell_fn(E, N.cells[d[0]], lambda p: (E.NOT(f[I[p][0]]) if I[p][1] else f[I[p][0]]) if p in I else None).items(): f[N.cells[d[0]]['ports'][o][0]] = r
            s.pop()
        return f[b0]
    def ev(bi): r = base(bi[0]); return E.NOT(r) if bi[1] else r
    for n in sorted(C):
        for again in (1, 0):                       # a second try with an empty table: the nodes of others count too
            try: bad = nexts(E, n, ev) != 0; st['exact: not 0'] += bad; break
            except Over:
                bad = True; E.free(); E = BDD(EXACT); f.clear(); vn.clear()
                if not again: st['exact: over the limit'] += 1
        if bad: out.append(n)
    return out
say('registers %d, candidates %d, logic cells %d' % (len(regs), len(C), len(cells)))
start(); say('first functions: %s' % dict(st)); todo = set(C)
fixpoint(todo); k = set(KNOWN) & CAND; say('from the list: %d names, %d in the netlist, %d new here' % (len(KNOWN), len(k), len(k - C)))
C |= k
while True:
    out = exact(); say('exact functions: %d of %d registers leave' % (len(out), len(C)))
    if not out: break
    C.difference_update(out)
print('PROVEN: %d registers are 0 from power-up on (inductive)' % len(C))
pickle.dump(sorted(C), open(OUT, 'wb'))
