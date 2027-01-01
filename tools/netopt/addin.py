#!/usr/bin/env python3
"""addin.py IN.pkl IN.vqm OUT.vqm EXC.txt|- ZEROS|- HOT.txt RTL.pkl: plain cells in front of an adder go into the adder's own cells, and small adders become plain cells.

A cell of a carry chain adds two functions of its inputs. Pins A, B and C go to both, D to the first only, F to the second only, and the two cells of an ALM share A and B. Many of
these inputs are free. The changes:
  in     a plain cell that only one cell of a chain reads is written into that cell
  code   the same where it fits only once the selects of a stretch of the chain (nets that three or more of its bits read) have a new code. Select states that give every bit the
         same two operands are one class. Two nets tell four classes apart. Such a net is a new plain cell, unless it is one of the selects as it stands
  plain  a chain of up to NETOPT_ADDIN_SHORT bits and the plain cells round it are mapped again as plain logic, by ABC with remap.py's recipes and checks

Timing is judged as in remap.py: the sum of all ends' risks may grow by NETOPT_REMAP_RISK for each ALM saved, and no net may be later than deep.py allows.
Paths the timing analysis does not hold to one clock (EXC.txt and ZEROS as for resplit.py): `in` never makes a sum less known, because a cell's output is known wherever all
values of its unknown inputs give the same. For `code` every mix of 0, 1 and unknown on such nets is tried, bit by bit: each sum must be known, with the same value, wherever it
was, and so must the carry to the next bit (Adders.asknown). `plain` has ABC prove it (remap.asknown). Logic behind an asynchronous input or a pin stays as it is.
wholeeq.py proves the result over whole cones."""
import sys, os, re, collections, itertools, pickle, time, tempfile, shutil
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, DIN, LC, CONST, emit, local_tt
from sooner import Smooth, hot, ends
from resplit import unknowns, setting, cost
import remap
RISK = remap.RISK; MOST = setting('NETOPT_ADDIN_NETS', 13); LEAST = setting('NETOPT_ADDIN_LEAST', .3); SHORT = setting('NETOPT_ADDIN_SHORT', 10); SIZE = 40; OPER = ('dataa', 'datab', 'datac', 'datad', 'dataf')

# ---- tables: over a sorted list of nets, bit v is the value at v, net i is bit i of v
def _var(k, i): s = 1 << i; return sum(((1 << s) - 1) << (s + 2 * s * j) for j in range(1 << (k - 1 - i)))
VAR = {(k, i): _var(k, i) for k in range(1, 14) for i in range(k)}
def full(k): return (1 << (1 << k)) - 1
def over(t, nets, to):
    """the table over the nets TO, which hold all of NETS"""
    k = len(to); out = 0
    for v in range(1 << len(nets)):
        if t >> v & 1:
            m = full(k)
            for j, b in enumerate(nets): x = VAR[(k, to.index(b))]; m &= x if v >> j & 1 else full(k) ^ x
            out |= m
    return out
def slim(nets, tabs):
    """without the nets none of the tables depends on"""
    k = len(nets); keep = [i for i in range(k) if any((t ^ t >> (1 << i)) & (full(k) ^ VAR[(k, i)]) for t in tabs)]
    if len(keep) == k: return list(nets), list(tabs)
    return [nets[i] for i in keep], [sum((t >> sum((v >> j & 1) << i for j, i in enumerate(keep)) & 1) << v for v in range(1 << len(keep))) for t in tabs]
def halves(t, k, i):
    """the table with net i at 0 and at 1, over the others"""
    low = (1 << i) - 1; return [sum((t >> ((v & low) | (v >> i) << (i + 1) | e << i) & 1) << v for v in range(1 << (k - 1))) for e in (0, 1)]
def compose(nets, tabs, b, un, ut):
    """net b replaced by the function (un, ut); None: too many nets"""
    to = sorted((set(nets) - {b}) | set(un)); k = len(to)
    if k > MOST: return None
    g = over(ut, un, to); rest = [x for x in nets if x != b]; out = []
    for t in tabs: a, c = (over(x, rest, to) for x in halves(t, len(nets), nets.index(b))); out.append((g & c) | (full(k) ^ g) & a)
    return slim(to, out)

# ---- the cell: which pins a pair of operand functions can take
_FORM = {}
def forms(nets, tabs):
    """[(nets both tables read, three at most; the net only the first reads or None; the net only the second reads or None)]: the ways one cell can hold the pair. Which of the two
    is the first may change with the nets both read: sum and carry don't tell"""
    key = (tuple(nets), tuple(tabs))
    if key in _FORM: return _FORM[key]
    n = len(nets); out = []; S = [tuple(sorted(t >> v & 1 for t in tabs)) for v in range(1 << n)] if n <= 5 else None
    for d in [None] + list(range(n)) if S else ():
        for f in [None] + list(range(n)):
            com = [i for i in range(n) if i not in (d, f)]
            if (f is not None and f == d) or len(com) > 3: continue
            D, F = [0] if d is None else [0, 1 << d], [0] if f is None else [0, 1 << f]
            if all(halved(S, sum((v >> k & 1) << i for k, i in enumerate(com)), D, F) for v in range(1 << len(com))): out.append((tuple(nets[i] for i in com), None if d is None else nets[d], None if f is None else nets[f]))
    _FORM[key] = out; return out
def halved(S, base, D, F):
    """(values of the first over its own net, of the second over its own) that give the pairs S, or None"""
    for f0 in itertools.product((0, 1), repeat=len(D)):
        for a2 in itertools.product((0, 1), repeat=len(F)):
            if all(tuple(sorted((f0[x], a2[y]))) == S[base | D[x] | F[y]] for x in range(len(D)) for y in range(len(F))): return f0, a2
    return None
def partners(w1, w2):
    """a form for each of an ALM's two cells and the nets on pins A and B, or None (w2 None: no second cell)"""
    for x in w1:
        for y in w2 if w2 is not None else [((), None, None)]:
            c1, c2 = set(x[0]), set(y[0])
            for k in range(3):
                for ab in itertools.combinations(sorted(c1 | c2), k):
                    if len(c1 - set(ab)) <= 1 and len(c2 - set(ab)) <= 1: return x, y, ab
    return None
def pinned(nets, tabs, form, ab):
    """({pin: net}, lut_mask) of a cell with this pair of operands"""
    com, d, f = form; pins = {p: b for p, b in zip(('dataa', 'datab'), ab) if b in com}; left = [b for b in com if b not in ab]
    if left: pins['datac'] = left[0]
    if d: pins['datad'] = d
    if f: pins['dataf'] = f
    S = [tuple(sorted(t >> v & 1 for t in tabs)) for v in range(1 << len(nets))]; at = {b: i for i, b in enumerate(nets)}; m = 0
    D, F = [0] if d is None else [0, 1 << at[d]], [0] if f is None else [0, 1 << at[f]]
    for abc in range(8):
        val = {pins[p]: abc >> i & 1 for i, p in enumerate(('dataa', 'datab', 'datac')) if p in pins}; f0, a2 = halved(S, sum(val[b] << at[b] for b in com), D, F)
        for x in (0, 1): m |= f0[x if d else 0] << (abc | x << 3); m |= (1 - a2[x if f else 0]) << (32 + (abc | x << 3))
    return pins, '%016X' % m

class Adders:
    def __init__(self, N, may=(), fixed=()): self.N = N; self.may, self.fixed = may, fixed; self.idx = 0; self.memo = {}
    def isadd(self, n): P = self.N.cells[n]['ports']; return ('sumout' in P or 'cout' in P) and 'sharein' not in P and 'shareout' not in P and self.N.cells[n]['params'].get('shared_arith') != 'on'
    def chains(self):
        N = self.N; nxt = {}; add = {n for n in N.lc if self.isadd(n)}
        for n in add:
            b = N.res(N.cells[n]['ports']['cin'][0])[0] if 'cin' in N.cells[n]['ports'] else None
            if b in N.drv and N.drv[b][1] == 'cout' and N.drv[b][0] in add: nxt[N.drv[b][0]] = n
        for h in sorted(add - set(nxt.values())):
            c = [h]
            while c[-1] in nxt: c.append(nxt[c[-1]])
            yield c
    def operands(self, n):
        """(nets, the two operands' tables) of a chain's cell"""
        N = self.N; P = N.cells[n]['ports']; m = int(N.cells[n]['params']['lut_mask'], 16); src = {p: N.res(P[p][0]) for p in OPER if p in P}; nets = sorted({b for b, _ in src.values()} - set(CONST)); T = [0, 0]
        for v in range(1 << len(nets)):
            a, b, c, d, f = (1 if p not in src else (CONST[src[p][0]] if src[p][0] in CONST else v >> nets.index(src[p][0]) & 1) ^ src[p][1] for p in OPER)
            T[0] |= (m >> (a | b << 1 | c << 2 | d << 3) & 1) << v; T[1] |= (1 ^ m >> 32 >> (a | b << 1 | c << 2 | f << 3) & 1) << v
        return slim(nets, T)
    def plain(self, u):
        N = self.N; ins, tt = local_tt(N.cells[u]); src = [N.res(N.cells[u]['ports'][p][0]) for p in ins]; nets = sorted({b for b, _ in src} - set(CONST))
        return nets, sum(tt[sum(((CONST[b] if b in CONST else v >> nets.index(b) & 1) ^ i) << k for k, (b, i) in enumerate(src))] << v for v in range(1 << len(nets)))
    def stays(self, c): return any(self.N.cells[n]['ports'][o][0] in self.fixed for n in c for o in ('sumout', 'cout') if o in self.N.cells[n]['ports'])
    def readers(self, b): return {r[0] for r in self.N.rd.get(b, ())}
    def price(self, u): return cost(len([p for p in DIN if p in self.N.cells[u]['ports']]))
    def front(self, n, depth):
        """(nets, tables, plain cells taken in) with up to DEPTH levels of cells in front taken in"""
        N = self.N; nets, tabs = self.operands(n); took = []; inside = {n}
        for _ in range(depth):
            for b in list(nets):
                e = N.drv.get(b)
                if not e or e[1] != 'combout' or not N.pure(e[0]) or b in N.asink or not self.readers(b) <= inside: continue
                un, ut = self.plain(e[0]); r = compose(nets, tabs, b, un, ut) if un else None
                if r: nets, tabs = r; took.append(e[0]); inside.add(e[0])
        return nets, tabs, took
    # -- a stretch
    def cofactor(self, nets, tabs, sel, v):
        own = [b for b in nets if b not in sel]; pos = [nets.index(b) for b in own]; base = sum((v >> sel.index(b) & 1) << i for i, b in enumerate(nets) if b in sel); out = []
        for t in tabs: nn, tt = slim(own, [sum((t >> (base | sum((w >> j & 1) << p for j, p in enumerate(pos))) & 1) << w for w in range(1 << len(own)))]); out.append((tuple(nn), tt[0]))
        return tuple(sorted(out))
    def fit(self, bits):
        """forms and pins for each ALM of the stretch, or None"""
        F = [forms(b[0], b[1]) for b in bits]; out = []
        if not all(F): return None
        for q in range(0, len(F), 2):
            w = partners(F[q], F[q + 1] if q + 1 < len(F) else None)
            if w is None: return None
            out.append(w)
        return out
    def stretch(self, bits, code=True):
        """(price of the new cells, bits as they go in, pins, code nets [(name, selects, table)]) or None"""
        w = self.fit(bits)
        if w: return 0.0, bits, w, []
        cnt = collections.Counter(b for x in bits for b in x[0]); sel = sorted(b for b, c in cnt.items() if c >= min(3, len(bits)))
        if not code or not 2 <= len(sel) <= 9 or max(len([b for b in x[0] if b not in sel]) for x in bits) > 4: return None
        cls = {}; own = {}
        for v in range(1 << len(sel)):
            own[v] = cls.setdefault(tuple(self.cofactor(x[0], x[1], sel, v) for x in bits), len(cls))
            if len(cls) > 4: return None
        best = None; K = len(cls)
        for perm in itertools.permutations(range(4 if K > 2 else 2), K):
            if K > 2 and perm[0] != 0: continue                                  # (inverting a code net changes nothing)
            ne = 2 if K > 2 else 1; new = []; names = []; price = 0.0
            for e in range(ne):
                nn, tt = slim(sel, [sum((perm[own[v]] >> e & 1) << v for v in own)])
                if len(nn) == 1: names.append((nn[0], tt[0] == 1)); continue     # a select as it stands, or inverted
                names.append(('*%d' % e, False)); new.append(('*%d' % e, nn, tt[0])); price += cost(len(nn)) if len(nn) <= 6 else 99
            if best and price >= best[0] or price > 50 or len({b for b, _ in names}) < ne: continue
            at = {}
            for v in own: at.setdefault(perm[own[v]], v)
            B = []
            for nets, tabs, took in bits:
                mine = [b for b in nets if b not in sel]; to = sorted(mine + [b for b, _ in names]); pos = [nets.index(b) for b in mine]; out = [0, 0]
                for x in range(1 << len(to)):
                    val = lambda b: x >> to.index(b) & 1
                    e = sum((val(b) ^ i) << j for j, (b, i) in enumerate(names)); v = at.get(e, at[perm[own[0]]]); y = sum((v >> sel.index(b) & 1) << i for i, b in enumerate(nets) if b in sel) | sum(val(b) << p for b, p in zip(mine, pos))
                    for q in (0, 1): out[q] |= (tabs[q] >> y & 1) << x
                B.append((*slim(to, out), took))
            w = self.fit(B)
            if w: best = (price, B, w, new)
        return best
    def cover(self, opts, L, code):
        """the best stretches: (ALMs, [(from, to, result of stretch, its ALMs)]); opts[d]: the bits with d levels taken in"""
        cut = sorted({*range(0, L, 2), L}); best = {0: (0.0, [])}
        for z, b in enumerate(cut[1:], 1):
            r = best[cut[z - 1]]
            for a in cut[:z]:
                for B in opts[1:]:
                    part = B[a:b]; have = sum(self.price(u) for x in part for u in x[2])
                    if have < .4 or best[a][0] + have <= r[0] + 1e-9: continue
                    s = self.stretch(part, code)
                    if s and best[a][0] + have - s[0] > r[0] + 1e-9: r = (best[a][0] + have - s[0], best[a][1] + [(a, b, s, have - s[0])])
            best[b] = r
        return best[L]
    def options(self, c):
        """changes for the chain c, the best first: (ALMs, what, (from, to), stretch)"""
        L = len(c); out = []
        if self.stays(c): return []
        base = [[self.front(n, d) for n in c] for d in (0, 1, 2)]
        for code in (True, False):
            g = self.cover(base, L, code)
            for a, b, s, v in g[1]:
                out.append((v, 'code' if s[3] else 'in', (a, b), s))
        out.sort(key=lambda o: -o[0]); return [o for o in out if o[0] >= LEAST]
    # -- unknown values
    def asknown(self, c, o):
        """is each sum of the change known, with the same value, wherever it was? Old and new side by side, a bit at a time: a bit whose nets and carry in are at least as known
        as before has to hand on a sum and a carry at least as known"""
        _, what, (a, b), (price, bits, pins, codes) = o; code = {tag: (sel, t) for tag, sel, t in codes}
        return all(self.bitknown(c[q], bits[q - a][2], *bits[q - a][:2], code) for q in range(a, b))
    def bitknown(self, n, took, nets, tabs, code):
        on, ot = self.operands(n); inner = {self.N.cells[u]['ports']['combout'][0]: self.plain(u) for u in took}; leaf = set()
        def down(b, tab):
            if b in tab:
                for x in tab[b][0]: down(x, tab)
            else: leaf.add(b)
        for b in on: down(b, inner)
        for b in nets: down(b, code)
        leaf = sorted(leaf); some = [b in self.may for b in leaf]
        if 3 ** sum(some) << (len(leaf) - sum(some)) > 60000: return False
        at = {b: i for i, b in enumerate(leaf)}; own = sorted(inner); ren = lambda bs: tuple(at.get(b, 'i%d' % own.index(b) if b in inner else b) for b in bs)      # (bits of one kind are asked once)
        key = (tuple(some), ren(on), tuple(ot), tuple((ren(inner[b][0]), inner[b][1]) for b in own), ren(nets), tuple(tabs), tuple((t, ren(code[t][0]), code[t][1]) for t in sorted(code)))
        if key in self.memo: return self.memo[key]
        def values(t, bs, val):
            """the values the tables give over all completions of the unknown nets"""
            base = sum(1 << i for i, b in enumerate(bs) if val(b)); x = [1 << i for i, b in enumerate(bs) if val(b) is None]
            return {tuple(y >> (base | sum(w for j, w in enumerate(x) if m >> j & 1)) & 1 for y in t) for m in range(1 << len(x))}
        def one(s): return next(iter(s)) if len(s) == 1 else None
        def reader(v, tab):
            memo = {}
            def val(b):
                if b in at: return v[at[b]]
                if b not in memo: r = one(values((tab[b][1],), tab[b][0], val)); memo[b] = None if r is None else r[0]
                return memo[b]
            return val
        def add(pairs, cin): return None if cin is None else one({f ^ g ^ cin for f, g in pairs}), one({f + g + x > 1 for f, g in pairs for x in ((0, 1) if cin is None else (cin,))})
        ok = True
        for v in itertools.product(*[(0, 1, None) if m else (0, 1) for m in some]):
            p0, p1 = values(ot, on, reader(v, inner)), values(tabs, nets, reader(v, code))
            if any(x is not None and x != y for cin in (0, 1, None) for x, y in zip(add(p0, cin), add(p1, cin))): ok = False; break
        self.memo[key] = ok; return ok
    # -- small adders as plain logic
    def window(self, c):
        """the chain c with the plain cells round it: (plain cells, {net: (inputs, table as in remap.py)}, nets read elsewhere), or None"""
        N = self.N; good = lambda n: n in N.lc and N.pure(n) and 2 <= len([p for p in DIN if p in N.cells[n]['ports']]) <= 6 and N.cells[n]['ports']['combout'][0] not in self.fixed
        turn = lambda nets, t: (list(nets), sum((t >> int(format(j, '0%db' % len(nets))[::-1], 2) & 1) << j for j in range(1 << len(nets))) if nets else t & 1)
        P = N.cells[c[-1]]['ports']; W = {}; inside = set(c); F = {}; carry = None
        if self.stays(c) or 'cout' in P and N.rd.get(P['cout'][0]): return None
        for n in c:
            nets, (f, a) = self.operands(n); P = N.cells[n]['ports']; ci = N.res(P['cin'][0]) if 'cin' in P else ('gnd', False); k = len(nets)
            if ci[0] in CONST: x = full(k) if CONST[ci[0]] ^ ci[1] else 0; to = nets
            else: to = nets + [ci[0]]; f, a = (t | t << (1 << k) for t in (f, a)); x = VAR[(k + 1, k)]
            for o, t in (('sumout', f ^ a ^ x), ('cout', f & a | x & (f | a))):
                if o in P: F[P[o][0]] = turn(*(lambda r: (r[0], r[1][0]))(slim(to, [t])))
        for n in c:
            for r in self.readers(N.cells[n]['ports'].get('sumout', [None])[0]):
                if good(r): inside.add(r); W[r] = 1
        if len(W) > SIZE: return None
        more = True
        while more:
            more = False
            for b in sorted({b for n in c for b in self.operands(n)[0]} | {b for n in W for b in self.plain(n)[0]}):
                e = N.drv.get(b)
                if len(W) < SIZE and e and e[1] == 'combout' and e[0] not in inside and good(e[0]) and b not in N.asink and self.readers(b) <= inside: inside.add(e[0]); W[e[0]] = 1; more = True
        for n in W: nets, t = self.plain(n); nets, (t,) = slim(nets, [t]); F[N.cells[n]['ports']['combout'][0]] = turn(nets, t)
        return sorted(W), F, [b for b in F if b in N.asink or not self.readers(b) <= inside]
    def small(self, c, d, L, tail):
        """[(ALMs, (plain cells of the window, {net: (inputs, table)}, new name of a net inside))] for the chain as plain logic, the best first"""
        w = self.window(c)
        if w is None or not w[2]: return []
        W, F, outs = w; ix = {}; nm = lambda b: ix.setdefault(b, 'n%d' % len(ix)); ins = sorted({b for I, t in F.values() for b in I if b not in F}); late = lambda b: max(L.of(b), 0.0)
        cells = {nm(b): ([nm(x) for x in I], t) for b, (I, t) in F.items()}; now = [sum(x) for x in zip(remap.price({n: (self.plain(n)[0], 0) for n in W}), [(len(c) + 1) // 2] * 3)]
        r = remap.job((0, d, [nm(b) for b in ins], [nm(b) for b in outs], cells, {nm(b): late(b) for b in ins}, {nm(b): max(L.of(b), -tail.get(b, -1e9)) for b in outs}, {nm(b) for b in ins if b in self.may})); back = {v: b for b, v in ix.items()}; out = []
        for _, how, C in r[1]:
            g = [x - y for x, y in zip(now, remap.price(C))][:2]
            if min(g) >= -.02 and sum(g) / 2 >= LEAST: out.append((sum(g) / 2, 'plain', how, (W, {back.get(x) if back.get(x) in outs else '*' + x: ([back[y] if back.get(y) in ins or back.get(y) in outs else '*' + y for y in I], t) for x, (I, t) in C.items()})))
        return sorted(out, key=lambda o: -o[0])
    # -- the netlist
    def own(self, n):
        """a copy of the cell of its own, so that the saved netlist keeps the old one"""
        c = self.N.cells[n]; self.N.cells[n] = {**c, 'ports': {p: list(v) for p, v in c['ports'].items()}, 'params': dict(c['params'])}
    def save(self): return dict(self.N.cells), dict(self.N.alias), dict(self.N.new_alias)
    def back(self, s): self.N.cells, self.N.alias, self.N.new_alias = s; self.N.build()
    def fresh(self, n):
        """a name for a new net beside the cell n"""
        while True:
            net = n.rsplit('|', 1)[0] + '|netopt_a%d' % self.idx; self.idx += 1
            if net not in self.N.drv and net not in self.N.alias and not self.N.rd.get(net) and net + '_I' not in self.N.cells: return net
    def cell(self, nets, t, out): return {'type': LC, 'ports': {**{p: [x] for p, x in zip(DIN, nets)}, 'combout': [out]}, 'params': {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': '%016X' % sum((t >> (v & (1 << len(nets)) - 1) & 1) << v for v in range(64))}}
    def put(self, c, o):
        """make the change o of the chain c; (cells of the chain written anew, new plain cells, cells that are plain now)"""
        N = self.N; lost = set(); done = []; new = []
        if o[1] == 'plain':
            W, C = o[3]; sums = {N.cells[n]['ports']['sumout'][0]: n for n in c if 'sumout' in N.cells[n]['ports']}; sums.update((N.cells[n]['ports']['combout'][0], n) for n in W); name = {x: self.fresh(c[0]) for x in C if x[0] == '*'}
            for n in [*c, *W]: del N.cells[n]
            for x, (I, t) in C.items():
                k = len(I); n = sums.get(x) or name[x] + '_I'; N.cells[n] = self.cell([name.get(y, y) for y in I], sum((t >> int(format(v, '0%db' % k)[::-1], 2) & 1) << v for v in range(1 << k)), name.get(x, x)); done.append(n)
            N.build(); return [], [], done
        _, what, (a, b), (price, bits, pins, codes) = o; name = {}
        for tag, sel, t in codes:
            net = name[tag] = self.fresh(c[0]); n = net + '_I'; N.cells[n] = self.cell(sel, t, net); N.lc.add(n); N.drv[net] = (n, 'combout'); new.append(n)
            for p, x in zip(DIN, sel): N.rd[x].add((n, p, 0))
        for q in range(a, b):
            x, y, ab = pins[(q - a) // 2]; P, mask = pinned(*bits[q - a][:2], y if (q - a) % 2 else x, ab); n = c[q]; self.own(n)
            for p in OPER:
                if p in N.cells[n]['ports']: lost.add(N.delin(n, p))
            for p, x in P.items(): x = name.get(x, x); N.cells[n]['ports'][p] = [x]; N.rd[x].add((n, p, 0))
            N.cells[n]['params']['lut_mask'] = mask; done.append(n)
        stk = list(lost)
        while stk:                                                               # plain cells nobody reads any more
            b = stk.pop(); d = N.drv.get(b)
            if d is None or not N.unread(b) or not N.pure(d[0]): continue
            for p in DIN:
                if p in N.cells[d[0]]['ports']: x = N.res(N.cells[d[0]]['ports'][p][0])[0]; N.rd[x].discard((d[0], p, 0)); stk.append(x)
            del N.drv[b]; del N.cells[d[0]]; N.lc.discard(d[0])
        return done, new, []

class Time:
    """the ends' risk of a netlist, by the limits of the one the step started from"""
    def __init__(self, N, hotfile, rtl):
        self.R = R = remap.Rooms(N, hotfile); self.start = hot(hotfile)[0]
        for name, ck, nets, n in ends(R.L): self.start.setdefault(ck, 0.0)
        if rtl:
            for b, m in remap.deepest(N, R.L, rtl).items(): R.cap[b] = min(R.cap.get(b, 1e9), m)
    def look(self, N):
        """(sum of the risks, nets later than they may be)"""
        R = self.R; R.N = N; R.L = Smooth(N, self.start, Smooth.COLD)
        return sum(map(R.worth, R.ends)), [b for b, m in R.cap.items() if (b in N.drv or b in R.L.thru) and R.L.of(b) > m + .01]

def main(argv):
    t0 = time.time(); N = NL(argv[1]); may, fixed = unknowns(argv[1], argv[4], argv[5]) if argv[4] != '-' else ((), ()); A = Adders(N, may, fixed); T = Time(N, argv[6], argv[7] if len(argv) > 7 else None)
    n0 = len(N.lc); risk0 = risk = T.look(N)[0]; st = collections.Counter(); got = 0.0; kinds = {'adder': set(), 'new': set(), 'plain': set()}; tmp = tempfile.mkdtemp(dir=os.path.dirname(os.path.abspath(argv[3])))
    name = lambda c: '|'.join(re.sub(r'[^|]*:', '', x) for x in c[0].split('|'))[-60:]
    def attempt(c, o):
        """is the change taken?"""
        nonlocal risk, got
        old = A.save(); done, new, plain = A.put(c, o); why = None
        try: N.loopcheck()
        except SystemExit: why = 'a loop'
        if why is None: r, late = T.look(N); why = 'a net later than it may be' if late else 'not worth the longer paths' if r - risk > RISK * o[0] else None
        if why: A.back(old); st['left out, ' + why] += 1; print('  no  %5.1f  %-5s %s: %s' % (o[0], o[1], name(c), why)); return False
        got += o[0]; st['taken: ' + o[1]] += 1; st['ALMs, ' + o[1]] += o[0]; kinds['adder'] |= set(done); kinds['new'] |= set(new); kinds['plain'] |= set(plain)
        print('  yes %5.1f  %-5s %s, %s; risk %+.1f' % (o[0], o[1], name(c), 'bits %d-%d' % (o[2][0], o[2][1] - 1) if o[1] != 'plain' else '%d bits, %s' % (len(c), o[2]), r - risk)); risk = r; sys.stdout.flush(); return True
    try:
        chains = list(A.chains()); print('%d chains; risk of all ends %.1f; %.0fs' % (len(chains), risk, time.time() - t0)); sys.stdout.flush(); remap.libs(tmp); tail = T.R.tails()
        for c in [c for c in chains if len(c) <= SHORT]:
            for o in A.small(c, tmp, T.R.L, tail)[:2]:
                if attempt(c, o): break
        chains = [(A.options(c), c) for c in A.chains()]
        for _, c in sorted(((o[0][0], c) for o, c in chains if o), key=lambda x: (-x[0], x[1][0])):
            refused = set()
            while True:                                                          # (after each change the chain is looked at anew)
                o = next((o for o in A.options(c) if o[1:3] not in refused), None)
                if o is None: break
                if o[1] == 'code' and not A.asknown(c, o): refused.add(o[1:3]); st['left out, less known than before'] += 1; print('  no  %5.1f  %-5s %s: less known than before' % (o[0], o[1], name(c)))
                elif not attempt(c, o): refused.add(o[1:3])
    finally: shutil.rmtree(tmp)
    N.loopcheck()
    for k in sorted(st): print('%8.1f  %s' % (st[k], k))
    print(emit(N, argv[1], argv[2], argv[3])); pickle.dump({k: sorted(n for n in v if n in N.cells) for k, v in kinds.items()}, open(argv[3] + '.kinds', 'wb'))            # for mutants.py
    print('into the adders: logic cells %d -> %d, %.1f ALMs by the price list; risk of the ends %.1f -> %.1f; %.0fs' % (n0, len(N.lc), got, risk0, risk, time.time() - t0))
if __name__ == '__main__': main(sys.argv)
