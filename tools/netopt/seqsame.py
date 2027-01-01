#!/usr/bin/env python3
"""seqsame.py IN.pkl IN.vqm OUT.vqm PROTECTED.txt EXC.txt SAME.txt PAIRS.txt: nets that hold the same value from power-up on, merged into one.
A register can always equal another one (the address register the RTL synthesis builds for a small memory, beside the source's own), and a logic
cell a register, another cell or a constant, although no function of the present state says so: it is true in the states the design reaches. The
passes and Quartus only merge what is equal in every state.
Candidates are the registers with the same data and controls, found here, and the pairs of SAME.txt, which samefind.py's long search found on an
earlier netlist (a line: the net that goes, the one that stays or 0 or 1, "~" in front if it is the inverse; "- REGEX": nets that stay two because a
placed fit had no time to spare there). They are only a guide: every pair is tried by induction with all the others (true at power-up, and true after
any clock edge if all were before it, whatever memories, DSP blocks, pins and the other clocks' registers do), and those that fail leave until none
does. Those that failed get a second try with clauses: two register bits that are never both at given levels, found round them and proven alike (never()). PAIRS.txt gets those that hold,
and the clauses (never()) they rest on;
samecheck.py proves them and the result on its own.
A pair stays as it is when the source asks to keep one of the registers, when one stands at a pin, when the two (or the registers and memories behind
two cells) do not run on the same clock under the same timing constraints, when a cell in the place of another one reaches a register of another
clock, or when the one that stays comes later."""
import sys, os, re, time, random, collections, subprocess, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); sys.setrecursionlimit(10**6)
from nl import NL, CONST, LC, LOUT, OUTS, cell_fn, emit
from xrob import Side, Rules, short, base, ASYNC_PORTS
from aigcec import AIG, ABC
class Net:
    """a netlist's nets: what is behind them (levels, launch points) and in front of them"""
    def __init__(self, pkl, exc):
        self.S = Side(pkl, ()); N = self.N = self.S.N; self.RU = Rules(exc, (self.S,)); self.lv = {}
        self.regs = {N.res(c['ports']['q'][0])[0]: n for n, c in N.cells.items() if c['type'] == 'dffeas'}
        self.anyfrom = {e['id'] for e in self.RU.exc if e['fnode'] is None or e['fclk']}      # constraints on every register in front, or on a whole clock's
        self.fr = collections.defaultdict(set); self.to = collections.defaultdict(set)
        for e in self.RU.exc:
            for b in e['fnode'] or (): self.fr[b].add(e['id'])
            for b in e['tnode'] or (): self.to[b].add(e['id'])
    def ids(self, b, to=False):
        """the constraints that name a register by its output net, or a memory or DSP block by its cell"""
        if b in self.regs: return frozenset((self.to if to else self.fr).get(b, ()))
        e = self.S.drvany.get(b); return frozenset((self.RU.tobase if to else self.RU.frbase).get(base(e[0]), ())) if e else frozenset()
    def clock(self, q): return self.N.res(self.N.cells[self.regs[q]]['ports']['clk'][0])
    def plain(self, b):
        """a register that only its clock changes"""
        P = self.N.cells[self.regs[b]]['ports'] if b in self.regs else None
        if P is None: return False
        for p, off in (('clrn', 1), ('prn', 1), ('aload', 0)):
            if p in P:
                x, i = self.N.res(P[p][0])
                if x not in CONST or CONST[x] ^ i != off: return False
        return True
    def cleared(self, b):
        """can something other than a clock edge change what a register, a memory or a DSP block puts out?"""
        if b in self.regs: return not self.plain(b)
        e = self.S.drvany.get(b); P = self.N.cells[e[0]]['ports'] if e else {}
        return any(self.N.res(s)[0] not in CONST for p in ('clr', 'clr0', 'clr1', 'aclr') for s in P.get(p, ()))
    def edges(self, b):
        """the clock edges that change what a register, a memory or a DSP block puts out: clock nets with their polarity"""
        e = self.S.drvany.get(b); P = self.N.cells[e[0]]['ports'] if e else {}
        return frozenset(x for p in ('clk', 'clk0', 'clk1') for s in P.get(p, ()) for x in (self.N.res(s),) if x[0] not in CONST)
    def behind(self, b):
        """the nets a net depends on without a clock"""
        d = self.N.drv.get(b)
        if d: return [self.N.res(s)[0] for p, ss in self.N.cells[d[0]]['ports'].items() if p not in LOUT for s in ss]
        k = self.S.launch(b); return [self.N.res(s)[0] for s in self.S.through(k)] if k[0] in ('mlab', 'dsp') else []
    def level(self, b):
        st = [b]
        while st:
            x = st[-1]
            if x in self.lv: st.pop(); continue
            nx = [] if x in CONST else self.behind(x); w = [y for y in nx if y not in self.lv]
            if w: st += w; continue
            self.lv[x] = 1 + max((self.lv[y] for y in nx), default=-1); st.pop()
        return self.lv[b]
    def signs(self, b):
        """clock and constraints of every register and memory behind a net: {(clock, constraints that name it)}"""
        seen = {b}; st = [b]; r = set()
        while st:
            x = st.pop()
            if x in CONST: continue
            nx = self.behind(x)
            if x not in self.N.drv:
                k = self.S.launch(x)
                if not nx or k[0] == 'mlab': r.add((k[0] if k[0] not in ('reg', 'mlab') or self.cleared(x) else 'clocked', self.edges(x), self.ids(x)))
            for y in nx:
                if y not in seen: seen.add(y); st.append(y)
        return r
    def oneclock(self, b):
        """the one clock edge that changes a net (through logic); None if there is none or more"""
        sg = self.signs(b); e = set().union(*[s[1] for s in sg]) if sg else set()
        return next(iter(e)) if len(e) == 1 and all(s[0] == 'clocked' and s[1] for s in sg) else None
    def ahead(self, b):
        """everything that takes a net's value, through logic: {(clock, a constraint relaxes every path to it)}; None: a pin or something without a clock"""
        seen = {b}; st = [b]; r = set(); N = self.N
        lax = lambda c: any(self.ids(self.N.res(s)[0], True) & self.anyfrom for p in OUTS.get(c['type'], ()) for s in c['ports'].get(p, ()))
        while st:
            x = st.pop()
            if x in N.asink: r.add(None)
            for rc, rp, ri in N.rd.get(x, ()):
                c = N.cells[rc]; t = c['type']
                if t == LC: out = [N.res(s)[0] for p in LOUT if p in c['ports'] for s in c['ports'][p]]
                elif t == 'dffeas':
                    r.add(None if rp in ASYNC_PORTS['dffeas'] or rp == 'clk' else (N.res(c['ports']['clk'][0]), lax(c))); continue
                elif t == 'cyclonev_mlab_cell' and rp == 'portbaddr': out = [N.res(s)[0] for s in c['ports'].get('portbdataout', ())]
                elif t in ('cyclonev_mlab_cell', 'cyclonev_ram_block'):
                    r |= {(N.res(c['ports'][p][0]), lax(c)) for p in ('clk0', 'clk1') if p in c['ports'] and N.res(c['ports'][p][0])[0] not in CONST}; continue
                elif t == 'cyclonev_mac':
                    r |= {(N.res(s), lax(c)) for s in c['ports'].get('clk', ()) if N.res(s)[0] not in CONST}; out = [N.res(s)[0] for p in ('resulta', 'resultb') for s in c['ports'].get(p, ())]
                else: r.add(None); continue
                for y in out:
                    if y not in seen: seen.add(y); st.append(y)
        return r
class Frame:
    """the functions of all nets, with every net of rel read as the one that stays; leaf(b): a net no logic cell drives"""
    def __init__(self, W, A, rel, leaf): self.W = W; self.A = A; self.rel = rel; self.leaf = leaf; self.m = {}
    def cell(self, c, get):
        A = self.A; N = self.W.N
        def I(p):
            if p not in c['ports']: return None
            b, i = N.res(c['ports'][p][0]); return get(b) ^ (1 if i else 0)
        return {c['ports'][o][0]: f for o, f in cell_fn(A, c, I).items()}
    def net(self, b0):
        N = self.W.N; st = [b0]; m = self.m
        while st:
            b = st[-1]
            if b in m: st.pop(); continue
            if b in CONST: m[b] = CONST[b]; st.pop(); continue
            if b in self.rel:
                k, v = self.rel[b]
                if k is None: m[b] = v; st.pop(); continue
                if k not in m: st.append(k); continue
                m[b] = m[k] ^ v; st.pop(); continue
            d = N.drv.get(b)
            if d is None: m[b] = self.leaf(b); st.pop(); continue
            c = N.cells[d[0]]; w = [x for p, ss in c['ports'].items() if p not in LOUT for x in (N.res(ss[0])[0],) if x not in m]
            if w: st += w; continue
            for o, f in self.cell(c, m.get).items():
                if o not in self.rel: m[o] = f
            st.pop()
        return m[b0]
    def own(self, b):
        """a net's function by its own cell, although it is one of rel"""
        c = self.W.N.cells[self.W.N.drv[b][0]]; return self.cell(c, self.net)[b]
    def next(self, q):
        """a register's value after the edge"""
        N = self.W.N; P = N.cells[self.W.regs[q]]['ports']; A = self.A; f = lambda p: self.net(N.res(P[p][0])[0]) ^ (1 if N.res(P[p][0])[1] else 0)
        v = f('d') if 'd' in P else 0
        if 'sload' in P: v = A.ite(f('sload'), f('asdata') if 'asdata' in P else 0, v)
        if 'sclr' in P: v = A.AND(f('sclr') ^ 1, v)
        return A.ite(f('ena'), v, self.net(q)) if 'ena' in P else v
def same(A, pairs, seconds=600):
    """which of these pairs of functions are equal? ABC on one network with an output for each"""
    todo = [i for i, (f, g) in enumerate(pairs) if f != g]; ok = {i: True for i in range(len(pairs)) if i not in set(todo)}
    if not todo: return ok
    seen = set(); order = []; st = [l >> 1 for i in todo for l in pairs[i]]
    while st:
        x = st[-1]
        if x in seen or A.n[x] is None: seen.add(x); st.pop(); continue
        w = [y >> 1 for y in A.n[x] if y >> 1 not in seen]
        if w: st += w; continue
        seen.add(x); order.append(x); st.pop()
    ins = sorted(x for x in seen if x and A.n[x] is None)
    with tempfile.TemporaryDirectory() as t:
        with open(t + '/m.blif', 'w') as o:
            o.write('.model m\n.inputs %s\n.outputs %s\n.names n0\n' % (' '.join('n%d' % x for x in ins), ' '.join('o%d' % i for i in todo)))
            for x in order: a, b = A.n[x]; o.write('.names n%d n%d n%d\n%d%d 1\n' % (a >> 1, b >> 1, x, a & 1 ^ 1, b & 1 ^ 1))
            for i in todo:
                f, g = pairs[i]; s = f & 1 ^ g & 1
                if f >> 1 == g >> 1: o.write('.names o%d\n%s' % (i, '1\n' if s else ''))
                else: o.write('.names n%d n%d o%d\n%s' % (f >> 1, g >> 1, i, '11 1\n00 1\n' if s else '10 1\n01 1\n'))
            o.write('.end\n')
        try: subprocess.run([ABC, '-c', 'read_blif %s/m.blif; strash; ifraig; dc2; ifraig -C 100000; write_blif %s/r.blif' % (t, t)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=seconds)
        except subprocess.TimeoutExpired: return {i: ok.get(i, False) for i in range(len(pairs))}
        L = open(t + '/r.blif').read().replace('\\\n', ' ').split('\n')
        for i, l in enumerate(L):
            w = l.split()[1:] if l.startswith('.names') else []
            if len(w) == 1 and re.fullmatch(r'o\d+', w[0]): ok[int(w[0][1:])] = L[i + 1].strip() != '1'
    return {i: ok.get(i, False) for i in range(len(pairs))}
def powerup(W, q): return 1 if W.N.cells[W.regs[q]]['params'].get('power_up', 'low') != 'low' else 0
class Step:
    """one graph for the steps of an induction: a free state in which the pairs of rel and the clauses hold, and the state after an edge"""
    def __init__(self, W, rel, clauses=()):
        A = self.A = AIG(40000000); self.W = W; self.rel = rel; self.now = Frame(W, A, rel, lambda b: A.var(('0', b))); self.after = {}
        self.first = Frame(W, A, rel, lambda b: powerup(W, b) if W.plain(b) else A.var(('0', b))); self.C = self.allof(clauses)
    def allof(self, clauses):
        L = [self.A.AND(self.now.net(a) ^ (1 - pa), self.now.net(b) ^ (1 - pb)) ^ 1 for a, pa, b, pb in clauses] or [1]
        while len(L) > 1: L = [self.A.AND(*L[i:i + 2]) if i + 1 < len(L) else L[i] for i in range(0, len(L), 2)]
        return L[0]
    def then(self, c):
        W, A, now = self.W, self.A, self.now
        if c not in self.after: self.after[c] = Frame(W, A, self.rel, lambda b: now.next(b) if W.plain(b) and W.clock(b) == c else A.var(('1', b)))
        return self.after[c]
def induction(W, rel, clauses=()):
    """rel: {net: (net of a lower or the same level or None, inverted or the constant)}. The nets whose pair is not shown to hold from power-up on. A pair of
    registers holds at power-up, and after any edge if all pairs and clauses held before it; so does a pair with a cell, or it holds in every such state"""
    T = Step(W, rel, clauses); A, now, first = T.A, T.now, T.first; no = set(); todo = []
    for x in sorted(rel, key=lambda b: (W.level(b), b)):
        k, v = rel[x]
        if x in W.regs:
            if powerup(W, x) != (v if k is None else powerup(W, k) ^ v): no.add(x)
            else: todo.append((x, [[(now.next(x), v if k is None else now.next(k) ^ v)]]))
        else:
            f = T.then(W.oneclock(x)); g = lambda F: v if k is None else F.net(k) ^ v
            todo.append((x, [[(now.own(x), g(now))], [(first.own(x), g(first)), (f.own(x), g(f))]]))
    for C in (1, T.C):                                     # first without the clauses, then with them
        ob = [(x, i, (A.AND(f, C), A.AND(g, C))) for x, ways in todo for i, w in enumerate(ways) for f, g in w]; r = same(A, [t[2] for t in ob]); bad = collections.defaultdict(set)
        for (x, i, _), n in zip(ob, range(len(ob))):
            if not r[n]: bad[x].add(i)
        todo = [(x, ways) for x, ways in todo if len(bad[x]) == len(ways)]
        if not todo or C == T.C: break
    return no | {x for x, _ in todo}
def support(A, f, name):
    return [name[l] for l in A.support(f)]
def never(W, rel, rest, say):
    """clauses (a, pa, b, pb) round the pairs of rest: register a is never pa while register b is pb, two registers of one clock. Tried are all pairs of
    registers behind a pair's difference and behind the next values of these. A random run from power-up and random states in which all hold throw most
    out, then those leave that are not kept by an edge while all others hold (ABC), until all that are left are"""
    T = Step(W, rel); A, now = T.A, T.now; cand = set(); regs = set(); name = lambda: {l: v[1] for v, l in A.vars.items()}
    def add(S):
        R = sorted(b for b in S if W.plain(b))
        if len(R) <= 70:
            for i, a in enumerate(R):
                for b in R[i + 1:]:
                    if W.clock(a) == W.clock(b): cand.update((a, pa, b, pb) for pa in (0, 1) for pb in (0, 1) if (powerup(W, a), powerup(W, b)) != (pa, pb))
            regs.update(R)
    for x, (k, v) in sorted(rest.items()):
        f = now.next(x) if x in W.regs else now.own(x); g = v if k is None else (now.next(k) if x in W.regs else now.net(k)) ^ v; add(support(A, A.XOR(f, g), name()))
    for q in sorted(regs):
        S = support(A, now.next(q), name())
        if len(S) <= 24 or sum(W.plain(b) for b in S) <= 24: add(S)
    nx = {q: now.next(q) for q in sorted(regs)}; nm = name(); R = random.Random(7); WD = 4096; M = (1 << WD) - 1; order = []; seen = set(); st = [f >> 1 for f in nx.values()]
    while st:
        x = st[-1]
        if x in seen or A.n[x] is None: seen.add(x); st.pop(); continue
        w = [y >> 1 for y in A.n[x] if y >> 1 not in seen]
        if w: st += w; continue
        seen.add(x); order.append(x); st.pop()
    ins = sorted((x, nm[2 * x]) for x in seen if x and A.n[x] is None); state = {q: M if powerup(W, q) else 0 for q in nx}; val = {0: 0}; cl = sorted(cand)
    def some():
        r = R.getrandbits(WD)
        if R.random() < .5: r &= R.getrandbits(WD) & R.getrandbits(WD)
        return r ^ (M if R.random() < .5 else 0)
    def edge(state):
        for x, b in ins: val[x] = state[b] if b in state else some()
        for x in order:
            a, b = A.n[x]; val[x] = (val[a >> 1] ^ (M if a & 1 else 0)) & (val[b >> 1] ^ (M if b & 1 else 0))
        return {q: val[f >> 1] ^ (M if f & 1 else 0) for q, f in nx.items()}
    def both(s, c): return (s[c[0]] ^ (0 if c[1] else M)) & (s[c[2]] ^ (0 if c[3] else M))
    for t in range(200):
        state = edge(state)
        if t < 8 or t % 8 == 7: cl = [c for c in cl if not both(state, c)]
    n0 = len(cl); calm = 0; t = 0
    while cl and calm < 12 and t < 600:
        # random states, one register of each clause that is broken turned round until all hold; a clause an edge breaks from there is not kept
        state = {q: some() for q in nx}; t += 1
        for i in range(30):
            wrong = 0
            for c in cl:
                v = both(state, c)
                if v: wrong |= v; r = R.getrandbits(WD); state[c[0]] ^= v & r; state[c[2]] ^= v & ~r
            if not wrong: break
        ok = M
        for c in cl: ok &= ~both(state, c)
        state = edge(state); k = [c for c in cl if not both(state, c) & ok]; calm = 0 if len(k) < len(cl) else calm + 1; cl = k
    say('clauses: %d of %d round %d registers left by a random run, %d by one edge from %d times 4096 random states' % (n0, len(cand), len(nx), len(cl), t)); n = 0
    bad = {c: A.AND(nx[c[0]] ^ (1 - c[1]), nx[c[2]] ^ (1 - c[3])) for c in cl}
    while cl:
        C = T.allof(cl); r = same(A, [(A.AND(bad[c], C), 0) for c in cl]); n += 1; k = [c for i, c in enumerate(cl) if r[i]]
        if len(k) == len(cl): break
        cl = k
    say('clauses: %d kept by every edge, %d rounds' % (len(cl), n)); return cl
def main(a):
    t0 = time.time(); W = Net(a[1], a[5]); N = W.N; prot = {l.strip() for l in open(a[4]) if l.strip()}; hold = []; cand = []; st = collections.Counter(); full = {}
    for b in list(W.regs) + list(N.drv): full[short(b)] = b
    G = collections.defaultdict(list)
    for q, n in W.regs.items():
        P = N.cells[n]['ports']; f = lambda p: N.res(P[p][0]) if p in P else None
        G[tuple(f(p) for p in ('clk', 'd', 'asdata', 'ena', 'sclr', 'sload', 'clrn', 'prn', 'aload'))].append(q)
    for v in G.values(): cand += [(q, v[0], 0) for q in v[1:]]
    st['pairs of registers with the same data and controls'] = len(cand)
    for l in open(a[6]):
        w = l.split()
        if not w or w[0][0] == '#': continue
        if w[0] == '-': hold.append(re.compile(w[1])); continue
        x = full.get(w[0]); y = w[1].lstrip('~'); v = int(w[1][0] == '~')
        if x is None or y not in ('0', '1') and y not in full: st['pairs of the list with a net that is not here'] += 1; continue
        cand.append((x, None, int(y)) if y in ('0', '1') else (x, full[y], v)); st['pairs of the list'] += 1
    # classes: nets joined by pairs, each with its inversion against the class's first
    root = {}; memb = {}
    def find(b):
        if b not in root: root[b] = (b, 0); memb[b] = [(b, 0)]
        return root[b]
    root[None] = (None, 0); memb[None] = [(None, 0)]
    for x, y, v in cand:
        (rx, ix), (ry, iy) = find(x), find(y)
        if rx == ry: continue
        if rx is None: (rx, ix), (ry, iy) = (ry, iy), (rx, ix)
        d = ix ^ iy ^ v
        for b, i in memb.pop(rx): root[b] = (ry, i ^ d); memb[ry].append((b, i ^ d))
    # what the induction can speak of: a register only its clock changes, a cell with registers and memories of one clock behind it
    def spoken(b):
        if b is None: return True
        if b in W.regs: return W.plain(b)
        return W.oneclock(b) is not None
    clocks = lambda b: W.clock(b) if b in W.regs else W.oneclock(b)
    rel = {}
    for r, ms in memb.items():
        ms = [m for m in ms if spoken(m[0]) or st.update(['left: not one clock behind it'])]
        if not ms: continue
        k, ik = (None, 0) if r is None else min(ms, key=lambda t: (W.level(t[0]), t[0] not in W.regs, t[0]))
        for b, i in ms:
            if b == k: continue
            if k is not None and clocks(b) != clocks(k): st['left: not one clock behind it'] += 1; continue
            rel[b] = (k, i ^ ik)
    def rounds(rel, clauses=()):
        """the pairs of rel that hold with one another; the rest, by net"""
        rel = dict(rel); out = {}; n = 0
        while rel:
            bad = induction(W, rel, clauses); n += 1
            if not bad: break
            for x in bad: out[x] = rel.pop(x)
        say('pairs: %d hold, %d not, %d clauses, %d rounds' % (len(rel), len(out), len(clauses), n)); return rel, out
    def say(l): print('%s; %.0fs' % (l, time.time() - t0)); sys.stdout.flush()
    rel, rest = rounds(rel); cl = []
    if rest and os.environ.get('NETOPT_SAME_NEVER', '1') == '1':
        # the clauses hold with the pairs shown so far, so with more as well
        cl = never(W, rel, rest, say)
        if cl: rel, rest = rounds({**rel, **rest}, cl)
    st['left: not shown equal'] = len(rest)
    # which of the proven pairs are merged, and into which net of their class
    CORE = (LC, 'dffeas', 'cyclonev_mlab_cell', 'cyclonev_ram_block', 'cyclonev_mac')
    def atpin(b):
        """a register or cell beside a pin: the fitter puts it into the pin's own cell"""
        if any(N.cells[r[0]]['type'] not in CORE for r in N.rd.get(b, ())): return True
        P = N.cells[W.regs[b]]['ports'] if b in W.regs else {}
        return any(x not in CONST and x not in N.drv and W.S.launch(x)[0] == 'async' for p in ('d', 'asdata') for s in P.get(p, ()) for x in (N.res(s)[0],))
    def keep(b): return b in prot or b in N.asink or atpin(b) or any(h.search(short(b)) for h in hold)
    def fits(x, k):
        """may x's readers read k?"""
        sx = W.signs(x)
        if k is None: return None                    # a constant is never late
        if len(sx) != 1: return 'left: other timing constraints'
        if W.level(k) > W.level(x) or x in W.regs and k not in W.regs: return 'left: the one that stays would come later'
        if W.signs(k) != sx or x in W.regs and (W.ids(x) != W.ids(k) or W.clock(x) != W.clock(k)): return 'left: other timing constraints'
        if x not in W.regs or k not in W.regs:       # two cells, or a cell and a register, settle at different times: only where one clock has to hold them
            if next(iter(sx))[2]: return 'left: a cell behind paths that may take longer'
            if W.ahead(x) != {(W.oneclock(x), False)}: return 'left: a cell in front of another clock, or of paths that may take longer'
        return None
    with open(a[7], 'w') as o:
        for a_, pa, b_, pb in cl: o.write('never %s %d %s %d\n' % (a_, pa, b_, pb))
        for x, (k, v) in sorted(rel.items()): o.write('%s %s\n' % (x, v if k is None else '~' * v + k))
    cl = collections.defaultdict(list); proven = len(rel)
    for x, (k, v) in rel.items(): cl[k].append((x, v))
    rel = {}
    for r, ms in cl.items():
        ms = ms + [(r, 0)]; stay = (None, 0) if r is None else min((m for m in ms if not keep(m[0])), key=lambda t: (t[0] not in W.regs, 'rdaddr_reg' in t[0], W.level(t[0]), t[0]), default=None)
        for x, v in ms:
            if x is None or stay and x == stay[0]: continue
            why = 'left: one of them has to stay' if keep(x) or stay is None else fits(x, stay[0])
            if why: st[why] += 1
            else: rel[x] = (stay[0], v ^ stay[1])
    lc, rg = len(N.lc), len(W.regs); two = sum(1 for x in rel if x in W.regs)
    for x, (k, v) in sorted(rel.items()):
        for rc, rp, ri in list(N.rd.get(x, ())):
            i = N.res(N.cells[rc]['ports'][rp][ri])[1]
            if k is None: N.setin(rc, rp, ri, 'vcc' if bool(i) ^ bool(v) else 'gnd', False)
            else: N.setin(rc, rp, ri, k, bool(i) ^ bool(v))
    N.settle(); N.loopcheck(); print(emit(N, a[1], a[2], a[3]))
    for k in sorted(st): print('%6d  %s' % (st[k], k))
    for x, (k, v) in sorted(rel.items()): print('  %s = %s%s' % (short(x), '~' if v and k else '', short(k) if k else v))
    print('always the same value: %d pairs shown; the readers of %d registers and %d cells read another net; logic cells %d -> %d, registers %d -> %d; %.0fs' % (proven, two, len(rel) - two, lc, len(N.lc), rg, sum(1 for c in N.cells.values() if c['type'] == 'dffeas'), time.time() - t0))
if __name__ == '__main__': main(sys.argv)
