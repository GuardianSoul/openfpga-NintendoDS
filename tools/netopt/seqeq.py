#!/usr/bin/env python3
"""seqeq.py OLD.pkl NEW.pkl [HINTS.pkl|-] [CUTS.pkl]: prove two post-map netlists with the same registers, RAMs, DSPs and pins
sequentially equivalent. Checked: the non-logic cells and their parameters are identical; every input of a RAM,
DSP, MLAB, pin or PLL cell and every plain alias is the same function; every register has the same clock, clear and
load inputs and the same next-state function  ena ? (sclr ? 0 : sload ? asdata : d) : q  (which of the controls it
uses may differ: one that is not connected is off, an enable on).
Functions are BDDs over the registers', RAMs' and pins' outputs. Logic that is cell for cell the same in both
netlists is cut away (a free variable), a few levels below the changed cells first, down to the leaves when a
difference shows. HINTS (groups of OLD nets claimed equal, as feq4.py writes them) are proven here first, each over
a cut below its nets and then to the leaves; a proven class is one variable, and logic above a merge keeps its
structural identity. A net that has the same name and a logic cell behind it in both netlists, but not the same
cells below, is first proven the same function over the nearest unchanged nets (shallow nets first, the nets proven
before as variables); a proven one is one variable in both netlists, so what lies above a restructured cell is
compared cell for cell again. CUTS (resplit.py) names, for such nets, OLD nets over which the two functions are the same:
these are tried first (OLD's logic down to those nets; NEW's, with OLD's logic for every net it reads that is proven
before). As with HINTS nothing is taken from the file but where to look. A pair whose BDDs grow too big (a restored carry
chain, xrob.py's undecided pins) goes to ABC over the same cut (aigcec.py: cec of the two functions as and-inverter
networks).  PASS is a proof. A pair not proven equal is tried by random simulation of both whole
netlists: a difference found there is a real one (FAIL); otherwise the result is INCOMPLETE. After NETOPT_PROOF_SECONDS
(1,200; a proof of a whole netlist takes 5 to 30) what is left counts as not proven."""
import sys, pickle, collections, time, os, random
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, BDD, Over, cell_fn, DIN, LOUT, OUTS, PLL, CONST, LC
from aigcec import AIG, cec
t0 = time.time()
X = NL(sys.argv[1]); Y = NL(sys.argv[2])
hints = pickle.load(open(sys.argv[3], 'rb'))[0] if len(sys.argv) > 3 and sys.argv[3] != '-' else []
cuts = pickle.load(open(sys.argv[4], 'rb')) if len(sys.argv) > 4 else {}
RADII = (0, 2, 4, 8, 12, None)           # 0: over the nets the changed cells read themselves
TMAX = float(os.environ.get('NETOPT_PROOF_SECONDS', '1200'))
def build(N, B, fn, b0, leafvar, stop):
    """BDD of net b0 in netlist N; stop(b) -> BDD for a net not to be expanded, or None"""
    st = [b0]
    while st:
        b = st[-1]
        if b in fn: st.pop(); continue
        if b in CONST: fn[b] = CONST[b]; st.pop(); continue
        d = N.drv.get(b)
        if d is None: fn[b] = leafvar(b); st.pop(); continue
        f = stop(b)
        if f is not None: fn[b] = f; st.pop(); continue
        c = N.cells[d[0]]; need = []
        for p, ss in c['ports'].items():
            if p in LOUT: continue
            bb = N.res(ss[0])[0]
            if bb not in fn and bb not in CONST: need.append(bb)
        if need: st.extend(need); continue
        def I(p):
            if p not in c['ports']: return None
            bb, ii = N.res(c['ports'][p][0]); f = CONST[bb] if bb in CONST else fn[bb]
            return B.NOT(f) if ii else f
        for o, f in cell_fn(B, c, I).items(): fn[c['ports'][o][0]] = f
        st.pop()
    return fn[b0]
class Vars:
    def __init__(self, B): self.B = B; self.vid = {}
    def __call__(self, key):
        v = self.vid.get(key)
        if v is None: v = len(self.vid); self.vid[key] = v
        return self.B.var(v)
# ---- 1. the non-logic cells must be the same cells
bad = []; CTLP = {'ena', 'sclr', 'sload', 'asdata'}
for n, c in X.cells.items():
    if c['type'] == LC: continue
    d = Y.cells.get(n)
    # a register may have other controls (ctl.py): its next-state function is compared as a whole. A control that is not
    # connected is off (enable: on)
    free = CTLP if c['type'] == 'dffeas' and 'aload' not in c['ports'] else set()
    if d is None or d['type'] != c['type'] or d['params'] != c['params'] or set(d['ports']) - free != set(c['ports']) - free or \
       any(len(d['ports'][p]) != len(c['ports'][p]) for p in c['ports'] if p in d['ports']) or \
       any(d['ports'][p] != c['ports'][p] for p in OUTS.get(c['type'], ()) if p in c['ports']): bad.append(n)
for n, c in Y.cells.items():
    if c['type'] != LC and n not in X.cells: bad.append(n)
# every alias that is not a mere __ALT_INV__ name (pins, plain or inverted, and renamed nets): same name, same polarity
pa = {a: b for a, (b, i) in X.alias.items() if '__ALT_INV__' not in a}; pb = {a: b for a, (b, i) in Y.alias.items() if '__ALT_INV__' not in a}
if set(pa) != set(pb) or any(X.alias[a][1] != Y.alias[a][1] for a in pa if a in pb): bad.append('aliases differ: %d / %d' % (len(pa), len(pb)))
print('non-logic cells: %d, with a different type, parameter, port list or output net: %d' % (sum(1 for c in X.cells.values() if c['type'] != LC), len(bad)))
for b in bad[:10]: print('   ', b)
# ---- 2. hints
clsnet = {}; nh = collections.Counter()
def below(nets, r):
    ins = set(); fr = set(nets)
    for lev in range(r):
        nx = set()
        for b in fr:
            d = X.drv.get(b)
            if d is None or d[0] in ins: continue
            ins.add(d[0])
            for p, ss in X.cells[d[0]]['ports'].items():
                if p not in LOUT: nx.add(X.res(ss[0])[0])
        fr = nx
    return ins
def hint_fns(g, inside, usecls, limit):
    B = BDD(limit); V = Vars(B); fn = {}; nets = set(n for n, i in g)
    def stop(b):
        k = clsnet.get(b) if usecls else None
        if k is not None and b not in nets:
            f = V(('K', k[0])); return B.NOT(f) if k[1] else f
        if inside is not None and X.drv[b][0] not in inside: return V(('L', b))
        return None
    return [(B.NOT(build(X, B, fn, n, lambda b: V(('L', b)), stop)) if i else build(X, B, fn, n, lambda b: V(('L', b)), stop)) for n, i in g]
if hints:
    dp = X.depth(); order = sorted(hints, key=lambda g: max(dp.get(x[0], 0) for x in g)); kid = 0
    for g in order:
        g = [x for x in g if x[0] in X.drv]
        if len(g) < 2: continue
        nets = [n for n, i in g]; ok = None; how = None
        for r in (2, 3, 6, 10, 16, None):
            try: fs = hint_fns(g, None if r is None else below(nets, r), True, 400000)
            except Over: break
            if all(f == fs[0] for f in fs): ok = g; how = 'cut %s' % r; break
        if ok is None:                    # to the leaves with no cut at all: only this can refute
            try:
                fs = hint_fns(g, None, False, 3000000); ok = [x for x, f in zip(g, fs) if f == fs[0]]; how = 'leaves'
            except Over: nh['groups too big'] += 1; continue
        nh['pairs proven'] += len(ok) - 1; nh['pairs refuted'] += len(g) - len(ok); nh['groups proven at ' + how] += 1
        if len(ok) > 1:
            kid += 1
            for n, i in ok: clsnet[n] = (kid, i ^ ok[0][1])
    print('hints: %s, %d classes, %.0fs' % (dict(sorted(nh.items())), kid, time.time() - t0)); sys.stdout.flush()
# ---- 3. structural ids; a net of a proven class takes the class's id, so logic above a merge keeps its id
INTERN = {}; fold = {}; namecls = {}
def intern(t):
    r = INTERN.get(t)
    if r is None: r = len(INTERN); INTERN[t] = r
    return r
def mksig(N, record):
    sg = {}; sinv = {}
    for b0 in list(N.drv):
        st = [b0]
        while st:
            b = st[-1]
            if b in sg: st.pop(); continue
            d = N.drv.get(b)
            if d is None: sg[b] = intern(('L', CONST.get(b, b))); sinv[b] = False; st.pop(); continue
            if b in namecls: sg[b] = intern(('K', namecls[b])); sinv[b] = False; st.pop(); continue
            c = N.cells[d[0]]; P = c['ports']; ch = []; need = []
            for p in sorted(P):
                if p in LOUT: continue
                bb, ii = N.res(P[p][0])
                if bb not in sg: need.append(bb)
                else: ch.append((p, sg[bb], ii ^ sinv[bb]))
            if need: st.extend(need); continue
            s = intern(('C', d[1], c['params']['lut_mask'], c['params'].get('extended_lut'), c['params'].get('shared_arith'), tuple(ch)))
            if record and b in clsnet: fold.setdefault(s, clsnet[b])
            k = fold.get(s)
            if k is None: sg[b] = s; sinv[b] = False
            else: sg[b] = intern(('K', k[0])); sinv[b] = k[1]
            st.pop()
    N.sg = sg; N.sinv = sinv
mksig(X, True); mksig(Y, False)
common = set(X.sg[b] for b in X.drv) & set(Y.sg[b] for b in Y.drv)
# ---- 3b. the same name in both netlists, a logic cell behind it in both, other cells below it
byname = [b for b in X.drv if b in Y.drv and (X.sg[b], X.sinv[b]) != (Y.sg[b], Y.sinv[b])]
if byname:
    dpx = X.depth(); pv = set(); nb = 0
    def nin(b):                                    # a cell that now reads another cell has more OLD inputs than that one
        P = X.cells[X.drv[b][0]]['ports']; return len(set(X.res(P[p][0])[0] for p in P if p not in LOUT))
    byname.sort(key=lambda b: (dpx.get(b, 0), nin(b), b))
    def near(N, b, r):
        """the nets up to r levels below b"""
        seen = {b}; fr = [b]
        for lev in range(r):
            nx = []
            for x in fr:
                d = N.drv.get(x)
                if d is None: continue
                for p, ss in N.cells[d[0]]['ports'].items():
                    if p in LOUT: continue
                    for sgn in ss:
                        y = N.res(sgn)[0]
                        if y not in seen: seen.add(y); nx.append(y)
            fr = nx
        return seen
    if cuts:                                       # each net after the nets its NEW cells read
        dpy = Y.depth(); byname.sort(key=lambda b: (dpy.get(b, 0), b))
    def overcut(b, L):
        """is net b the same function in both over the OLD nets L?"""
        B = BDD(400000); V = Vars(B); fnx = {}; leaf = lambda x: V(('L', x))
        def stopx(x): return leaf(x) if x in L and x != b else None
        def stopy(x):
            if x != b and x in X.drv and (x in pv or (X.sg[x], X.sinv[x]) == (Y.sg[x], Y.sinv[x])): return build(X, B, fnx, x, leaf, stopx)
            return None
        try: return build(X, B, fnx, b, leaf, stopx) == build(Y, B, {}, b, leaf, stopy)
        except Over: return False
    nc = nabc = 0
    for b in byname:
        if b in cuts and overcut(b, set(cuts[b])): pv.add(b); nc += 1; continue
        # r: unchanged and proven nets this close below b, in either netlist, are looked into in both (a cell that
        # now reads an existing cell in place of two of its inputs is the same function only with that cell's own
        # inputs in view; the same nets must be open on both sides, or the two cuts differ). A cell split again
        # (resplit.py) may read a cell that reads a cell that ...: three and four levels, for what is left only
        for r in (0, 1, 2, 3, 4):
            nx_, ny_ = near(X, b, r), near(Y, b, r); opn = nx_ | ny_
            ops = set(X.sg[x] for x in nx_ if x in X.sg) | set(Y.sg[y] for y in ny_ if y in Y.sg)
            def both(B):
                V = Vars(B); fnx = {}; leaf = lambda x: V(('L', x))
                def mkstop(N):
                    def stop(x):
                        if x in opn or N.sg[x] in ops:
                            # a net proven before, looked into from NEW: its OLD cells stand for it (the same function),
                            # so a chain of cells that each read an existing cell needs no deeper view than one cell
                            if N is Y and x in pv: return build(X, B, fnx, x, leaf, stopx)
                            return None
                        if x in pv: return V(('P', x))
                        sx = N.sg[x]
                        if sx in common:
                            f = V(('S', sx)); return B.NOT(f) if N.sinv[x] else f
                        return None
                    return stop
                stopx = mkstop(X)
                def fnof(N): return build(N, B, fnx if N is X else {}, b, leaf, stopx if N is X else mkstop(Y))
                return fnof(X), fnof(Y)
            B = BDD(200000); big = False
            try: fx, fy = both(B); eq = fx == fy
            except Over: B.free(); B = AIG(); eq = cec(B, *both(B), 10); nabc += 1; big = not eq
            B.free()                                   # (the functions above refer to each other: nothing else frees it)
            if eq: pv.add(b)
            if eq or big: break                        # (a deeper cut only grows)
    kid0 = max([k for k, i in clsnet.values()] or [0])
    for j, b in enumerate(sorted(pv)): namecls[b] = ('N', kid0 + 1 + j)
    print('nets with the same name and other cells below: %d, proven the same function over the nearest unchanged nets: %d%s%s, %.0fs'
          % (len(byname), len(pv) - nc, ', over the nets named: %d of %d' % (nc, len(cuts)) if cuts else '', ', %d tried by ABC' % nabc if nabc else '', time.time() - t0)); sys.stdout.flush()
    if pv:
        INTERN.clear(); fold.clear(); mksig(X, True); mksig(Y, False)
        common = set(X.sg[b] for b in X.drv) & set(Y.sg[b] for b in Y.drv)
ISK = set(i for t, i in INTERN.items() if t[0] == 'K')
def sid(N, s):
    b, i = N.res(s)
    if b in N.sg: return N.sg[b], i ^ N.sinv[b]
    return ('L', CONST.get(b, b)), i
def expand_set(r):
    """ids of the common logic within r levels below a changed cell, in either netlist"""
    if r is None: return None
    ex = set()
    for N in (X, Y):
        fr = set()
        for b, d in N.drv.items():
            if N.sg[b] not in common:
                for p, ss in N.cells[d[0]]['ports'].items():
                    if p not in LOUT: fr.add(N.res(ss[0])[0])
        for lev in range(r):
            nx = set()
            for b in fr:
                d = N.drv.get(b)
                if d is None or N.sg[b] in ex or N.sg[b] in ISK: continue
                for o in LOUT:
                    if o in N.cells[d[0]]['ports']: ex.add(N.sg[N.cells[d[0]]['ports'][o][0]])
                for p, ss in N.cells[d[0]]['ports'].items():
                    if p not in LOUT: nx.add(N.res(ss[0])[0])
            fr = nx
    return ex
class Fn:
    def __init__(self, N, B, V, ex):
        self.N = N; self.B = B; self.V = V; self.ex = ex; self.fn = {}
    def stop(self, b):
        N = self.N; s = N.sg[b]
        if s in ISK or (self.ex is not None and s in common and s not in self.ex):
            f = self.V(('S', s)); return self.B.NOT(f) if N.sinv[b] else f
        return None
    def get(self, s):
        b, inv = self.N.res(s)
        f = build(self.N, self.B, self.fn, b, lambda x: self.V(('L', x)), self.stop)
        return self.B.NOT(f) if inv else f
# ---- 4. the pairs
pairs = []
for n, c in X.cells.items():
    if c['type'] == LC or n not in Y.cells or n in bad: continue
    d = Y.cells[n]
    if c['type'] == 'dffeas':
        for p in c['ports']:
            if p in ('q', 'd', 'ena', 'sclr', 'sload', 'asdata'): continue
            pairs.append((n + '.' + p, 'net', (c['ports'][p][0], d['ports'][p][0])))
        if 'aload' in c['ports'] and 'asdata' in c['ports']: pairs.append((n + '.asdata', 'net', (c['ports']['asdata'][0], d['ports']['asdata'][0])))
        pairs.append((n + '.next', 'reg', n))
    else:
        outs = OUTS.get(c['type'], ())
        for p, ss in c['ports'].items():
            if p in outs: continue
            for i, (s, t) in enumerate(zip(ss, d['ports'][p])):
                if 'unconnected_wire' in s and 'unconnected_wire' in t: continue
                pairs.append(('%s.%s[%d]' % (n, p, i), 'net', (s, t)))
for a in pa:
    if a in pb: pairs.append(('alias ' + a, 'net', (pa[a], pb[a])))
REGP = ('d', 'ena', 'sclr', 'sload', 'asdata')
todo = []; st = collections.Counter()
for lab, kind, pl in pairs:
    if kind == 'net': same = sid(X, pl[0]) == sid(Y, pl[1])
    else:
        cp, dq = X.cells[pl]['ports'], Y.cells[pl]['ports']
        same = all((p in cp) == (p in dq) and (p not in cp or sid(X, cp[p][0]) == sid(Y, dq[p][0])) for p in REGP)
    if same: st['the same cell for cell (above proven merges)'] += 1
    else: todo.append((lab, kind, pl))
print('compared: %d inputs and next-state functions; %d the same cell for cell; %d to prove' % (len(pairs), len(pairs) - len(todo), len(todo))); sys.stdout.flush()
def value(F, kind, pl, which):
    B = F.B; N = F.N
    if kind == 'net': return F.get(pl[which])
    P = N.cells[pl]['ports']
    def g(p, dflt): return F.get(P[p][0]) if p in P else dflt
    q = F.V(('L', P['q'][0]))
    return B.ite(g('ena', 1), B.ite(g('sclr', 0), 0, B.ite(g('sload', 0), g('asdata', 0), g('d', 0))), q)
W = 4096; FULL = (1 << W) - 1
class Sim:
    def __init__(self, N): self.N = N; self.val = {}
    def leaf(self, b):
        random.seed(b); return random.getrandbits(W)
    def get(self, s):
        b, inv = self.N.res(s); v = self.base(b)
        return FULL ^ v if inv else v
    def base(self, b0):
        N = self.N; val = self.val; st = [b0]
        while st:
            b = st[-1]
            if b in val: st.pop(); continue
            if b in CONST: val[b] = FULL if CONST[b] else 0; st.pop(); continue
            d = N.drv.get(b)
            if d is None: val[b] = self.leaf(b); st.pop(); continue
            c = N.cells[d[0]]; P = c['ports']; need = [N.res(ss[0])[0] for p, ss in P.items() if p not in LOUT and N.res(ss[0])[0] not in val]
            if need: st.extend(need); continue
            m = int(c['params']['lut_mask'], 16)
            def I(p):
                if p not in P: return FULL
                bb, ii = N.res(P[p][0]); return val[bb] ^ (FULL if ii else 0)
            a, b_, cc, dd, e, f, g = (I(p) for p in DIN)
            ext = c['params'].get('extended_lut') == 'on'; sh = c['params'].get('shared_arith') == 'on'
            def lut4(mask16, x):
                r = 0
                for idx in range(16):
                    if (mask16 >> idx) & 1:
                        t = FULL
                        for i in range(4): t &= x[i] if (idx >> i) & 1 else (FULL ^ x[i])
                        r |= t
                return r
            m0, m1, m2, m3 = m & 0xFFFF, (m >> 16) & 0xFFFF, (m >> 32) & 0xFFFF, (m >> 48) & 0xFFFF
            if 'combout' in P:
                c1 = g if ext else cc
                f0 = lut4(m0, [a, b_, cc, dd]); f1 = lut4(m1, [a, b_, c1, dd]); f2 = lut4(m2, [a, b_, cc, dd]); f3 = lut4(m3, [a, b_, c1, dd])
                g0 = (e & f1) | ((FULL ^ e) & f0); g1 = (e & f3) | ((FULL ^ e) & f2)
                val[P['combout'][0]] = (f & g1) | ((FULL ^ f) & g0)
            if any(x in P for x in ('sumout', 'cout', 'shareout')):
                f0 = lut4(m0, [a, b_, cc, dd]); f2 = lut4(m2, [a, b_, cc, dd])
                ci = I('cin') if 'cin' in P else 0
                a2 = (I('sharein') if 'sharein' in P else 0) if sh else (FULL ^ lut4(m2, [a, b_, cc, f]))
                if 'sumout' in P: val[P['sumout'][0]] = f0 ^ a2 ^ ci
                if 'cout' in P: val[P['cout'][0]] = (f0 & a2) | (f0 & ci) | (a2 & ci)
                if 'shareout' in P: val[P['shareout'][0]] = f2
            st.pop()
        return val[b0]
    def value(self, kind, pl, which):
        if kind == 'net': return self.get(pl[which])
        P = self.N.cells[pl]['ports']
        def g(p, dflt): return self.get(P[p][0]) if p in P else dflt
        q = self.leaf(P['q'][0]); ena = g('ena', FULL); sclr = g('sclr', 0); sload = g('sload', 0)
        nx = (FULL ^ sclr) & ((sload & g('asdata', 0)) | ((FULL ^ sload) & g('d', 0)))
        return (ena & nx) | ((FULL ^ ena) & q)
# a real difference shows in random simulation at once; no BDD is built to its limit for one
SX = Sim(X); SY = Sim(Y)
early = [lab for lab, kind, pl in todo if SX.value(kind, pl, 0) != SY.value(kind, pl, 1)]
if early:
    print('DIFFERENT (shown by simulation): %d' % len(early))
    for l in early[:20]: print('    ' + l[-110:])
    print('%.0fs RESULT FAIL' % (time.time() - t0)); sys.exit(1)
left = todo; noteq = []
def key_of(kind, pl): return (sid(X, pl[0]), sid(Y, pl[1])) if kind == 'net' else pl
def stage(name, ex, left, prove):
    """one way to prove what is left; the pins of a memory's blocks share their nets: each pair of nets once"""
    nxt = []; done = {}
    for lab, kind, pl in left:
        if time.time() - t0 > TMAX: nxt.append((lab, kind, pl)); continue
        k = key_of(kind, pl)
        if k not in done: done[k] = prove(ex, kind, pl)
        if done[k]: st[name] += 1
        elif done[k] is None: nxt.append((lab, kind, pl))
        else: noteq.append((lab, kind, pl))
    print('%s: %d left, %.0fs' % (name, len(nxt), time.time() - t0)); sys.stdout.flush()
    return nxt
def by_bdd(ex, kind, pl):
    """over a cut: equal, or not decided"""
    global FB
    for again in (0, 1):
        if FB is None or FB[0] is not ex: B = BDD(400000); V = Vars(B); FB = (ex, B, Fn(X, B, V, ex), Fn(Y, B, V, ex))
        try: return value(FB[2], kind, pl, 0) == value(FB[3], kind, pl, 1) or None
        except Over: FB[1].free(); FB = None
def by_abc(ex, kind, pl):
    """to the leaves (registers, memory and DSP outputs, pins): equal, different, or not decided"""
    global GA
    if GA is None: G = AIG(); V = Vars(G); GA = (G, Fn(X, G, V, ex), Fn(Y, G, V, ex))
    return cec(GA[0], value(GA[1], kind, pl, 0), value(GA[2], kind, pl, 1), 30)
FB = GA = None
# the nearest cut first; then ABC over the whole cones (a restored carry chain with muxes behind it overflows a BDD at
# every cut and takes ABC a tenth of a second); then deeper cuts for what ABC leaves open
for r in RADII:
    if left: left = stage('equal, cut %s levels below the changes' % r if r is not None else 'equal, to the leaves', expand_set(r), left, by_bdd)
    if left and r == RADII[0]: left = stage('equal, to the leaves by ABC', None, left, by_abc)
    if time.time() - t0 > TMAX: print('stopped after %.0f seconds' % TMAX); break
for k, v in sorted(st.items()): print('  %6d %s' % (v, k))
# ---- 5. what is not proven: random simulation of both whole netlists decides "really different"
diff = []; und = []
if noteq or left:
    for lab, kind, pl in noteq + left:
        (diff if SX.value(kind, pl, 0) != SY.value(kind, pl, 1) else und).append(lab)
print('DIFFERENT (shown by simulation): %d' % len(diff))
for l in diff[:20]: print('    ' + l[-110:])
print('not proven, no difference seen in %d random patterns: %d' % (W, len(und)))
for l in und[:20]: print('    ' + l[-110:])
ok = not bad and not diff and not und
print('%.0fs RESULT %s' % (time.time() - t0, 'PASS' if ok else ('FAIL' if (diff or bad) else 'INCOMPLETE')))
sys.exit(0 if ok else (1 if (diff or bad) else 2))
