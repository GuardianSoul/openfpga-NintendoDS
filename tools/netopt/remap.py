#!/usr/bin/env python3
"""remap.py IN.pkl IN.vqm OUT.vqm EXC.txt|- ZEROS|- HOT.txt [RTL.pkl]: windows of logic cells are mapped again by ABC, and the result is taken
where every price list says that it is smaller. Several rounds, each with other windows, on the result of the one before.

A window is a group of up to some tens or hundreds of plain cells that lie close together (nets they share). Its outputs, the nets
something outside reads, keep their names and their functions of its inputs, so every window can be judged alone and
wholeeq.py proves the whole step (both netlists over their whole cones between registers, memories, DSP blocks and pins).
Each window goes through a few recipes (RECIPES): the present cells with what they need not tell apart taken out (mfs2) and
packed anew (lutpack), or the logic mapped from scratch with several structures to choose from (dch, if), for area or for the
arrival times of its inputs.

What a cell costs: PRICES, below, two lists, by what an ALM can hold and by Quartus's estimate. A form is taken only where neither says that it
costs more; the gain is their mean.

Timing: sooner.py's estimate and its measure of what a longer path costs. HOT (hotlist.py) says how late the estimate may find each
end before a placed fit is short of time there; an end it does not name had 3 ns or more to spare and counts as if it had 3, or
the limit that one in twenty of the named buses of its clock is below. The sum of the risks of all ends (sooner.risk) may grow by RISK (0.2) for each ALM saved, the price at which sooner.py buys it back.
No path into a register of another clock, a clear or a pin gets longer at all, and logic behind a register or pin that starts at no
clock HOT names stays as it is.

Paths the timing analysis does not hold to one clock (EXC.txt and ZEROS as for resplit.py): where an input of a window can be unknown in
xrob.py's check, ABC must also prove, for every mix of 0, 1 and unknown on such inputs, that each output is known, with the same
value, wherever it was (a cell is known where all values of its unknown inputs give the same). As a cell never gets less known when
an input gets more known, no pin the path check looks at can then get worse. Logic behind an asynchronous input or a pin stays as it is.
Cells of seven inputs stay too: ABC does not know them."""
import sys, os, re, random, collections, subprocess, multiprocessing, time, tempfile, shutil, pickle
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, DIN, LOUT, LC, CONST, emit, arrival
from late import Late, PIN, CARRY_IN
import deep
import resplit
from resplit import Net, ones, var, hexmask, unknowns, setting
from sooner import Smooth, hot, ends, risk, NEVER
from aigcec import ABC
ROUNDS = setting('NETOPT_REMAP_ROUNDS', '40,20,s,60,30,15,s,12,s').split(','); ALTS = setting('NETOPT_REMAP_ALTS', 4)
SLOW = 1.0
RISK, FREE, ROOM = setting('NETOPT_REMAP_RISK', .2), setting('NETOPT_REMAP_FREE', 3.0), setting('NETOPT_REMAP_ROOM', 2.7)
DEEP = setting('NETOPT_REMAP_DEEP', .7)
# What a plain cell of 0 to 7 inputs costs (README.md, "What a cell costs"). HALVES, resplit.py's prices: a cell of six or seven inputs takes an ALM,
# a smaller one half of one, a little more with five inputs because its partner must share some, and an input costs something too. ESTIMATE:
# Quartus's own prices before the placement. A change must be no dearer by either.
HALVES = [0, .47, .49, .51, .53, .60, .97, 1.14]; ESTIMATE = [0, .455, .455, .455, .455, .455, .776, 1.0]; ALMS = [0, .5, .5, .5, .5, .5, 1.0, 1.0]
PRICES = (HALVES, ESTIMATE); MEAN = [sum(x) / len(PRICES) for x in zip(*PRICES)]
WIRE = .01                                                      # (MEAN as resplit.py takes it: so much a cell by its size, so much an input)
END = 'mfs2 -a -e -W 4 -F 100 -M 1000'
# A recipe is one to three passes, and before a pass marked `less` the cells first lose the inputs they need not tell apart. A pass makes a structure (st: the
# cells' own, fx: common cubes taken out first, fxx: only ANDs, XORs and muxes; rs, s2, s3, s4: rewritten by resub, &syn2, &syn3, &syn4), with choices of
# structure where it says ch (dch), and maps it by a price list (m: the mean, h: HALVES, q: ESTIMATE) or for the arrival times (t); `if` without -K
# takes sizes, prices and delays from the library. The 16 are the best together among 320 of 1 to 3 passes tried on 320 windows of 20 to 60 cells.
STRUCT = {'st': '', 'fx': 'sop; fx; ', 'fxx': 'sop; fx -x; ', 'rs': 'strash; resub -K 8 -N 2; rewrite; resub -K 10; balance; ', **{'s%d' % i: 'strash; &get -n; &syn%d; &put; ' % i for i in (2, 3, 4)}}
MAP = {'m': 'read_lut mean.lib; %sif -a; ', 'h': 'read_lut p1.lib; %sif -a; ', 'q': 'read_lut p2.lib; %sif -a; ', 't': 'read_lut time.lib; %sif -F 2 -A 4; '}
def recipe(name):
    s = 'read_lut mean.lib; mfs2 -a -e -W 6 -F 200 -M 3000; ' if name.startswith('less ') else ''
    for x in name.replace('less ', '').split(', '):
        w = x.split(); s += STRUCT[w[0]] + MAP[w[-1]] % ('strash; dch; ' if 'ch' in w else 'strash; ') + END + '; '
    return s.rstrip('; ')
RECIPES = {n: recipe(n) for n in ('fx ch q, st h', 'less s4 ch q, rs q, st ch t', 's3 ch h, s3 m', 'fxx h, fxx m, fxx h', 'fx ch t, st ch t', 'rs ch t, st q', 's3 t', 'less s3 m, fxx m', 'less st q',
                                  'less rs ch m, s4 ch h, s3 h', 'st ch m, fx m', 'less s2 ch t, rs ch t', 'st q', 'less st ch q', 'fx ch t, fx t', 's4 ch h, rs t')}
BUF = var(1, 0); INV = BUF ^ ones(1)
def libs(d):
    for nm, P, k in [('p%d' % (i + 1), P, 6) for i, P in enumerate(PRICES)] + [('mean', MEAN, 6)]:
        open('%s/%s.lib' % (d, nm), 'w').write(''.join('%d %.3f 1\n' % (j, P[j]) for j in range(1, k + 1)))
    open(d + '/time.lib', 'w').write(''.join('%d %.3f %s\n' % (j, MEAN[j], ' '.join('%.2f' % (PIN[i] + .85) for i in range(j))) for j in range(1, 7)))    # the latest input on the fastest pin, an average wire
def price(cells):
    h = collections.Counter(len(I) for I, t in cells.values()); return [sum(P[k] * v for k, v in h.items()) for P in PRICES + (ALMS,)]
def flip(t, k, i):
    """table t over k nets with net i inverted"""
    s = 1 << (k - 1 - i); z = ones(k) ^ var(k, i); return (t & z) << s | t >> s & z
def writeblif(path, ins, outs, cells, arr, req):
    with open(path, 'w') as o:
        o.write('.model m\n.inputs %s\n.outputs %s\n' % (' '.join(ins), ' '.join(outs)))
        for x in ins: o.write('.input_arrival %s %.2f %.2f\n' % (x, arr[x], arr[x]))
        for x in outs: o.write('.output_required %s %.2f %.2f\n' % (x, req[x], req[x]))
        for x, (I, t) in cells.items():
            n = len(I) if t else 0; o.write('.names %s %s\n' % (' '.join(I[:n]), x))            # (ABC refuses inputs without a row)
            if n == 0 and t & 1: o.write('1\n')
            if n: o.write(''.join('%s 1\n' % format(j, '0%db' % n) for j in range(1 << n) if t >> j & 1))
        o.write('.end\n')
def readblif(path):
    F = {}; cur = None; buf = ''
    for l in open(path):
        l = l.rstrip('\n')
        if l.endswith('\\'): buf += l[:-1] + ' '; continue
        l = buf + l; buf = ''
        if not l or l[0] == '#': continue
        w = l.split()
        if w[0] == '.names': cur = [w[1:-1], 0, 0]; F[w[-1]] = cur
        elif l[0] == '.': cur = None
        elif cur is not None:
            c = w[0] if cur[0] else ''; k = len(cur[0]); t = ones(k)
            for i, ch in enumerate(c):
                if ch != '-': t &= var(k, i) if ch == '1' else ones(k) ^ var(k, i)
            cur[1] |= t; cur[2] |= w[-1] == '0'
    return {x: (I, t ^ ones(len(I)) if off else t) for x, (I, t, off) in F.items()}
def tidy(F, outs):
    """ABC's network without buffers and inverters but for those an output needs; {net: (inputs, table)}, outputs under their own names"""
    def look(x):
        inv = 0; n = 0
        while x in F and len(F[x][0]) == 1 and F[x][1] in (BUF, INV):
            inv ^= F[x][1] == INV; x = F[x][0][0]; n += 1; assert n < 100
        return x, inv
    ren = {}
    for o in outs:
        x, i = look(o)
        if x != o and not i and x in F and x not in outs and x not in ren: ren[x] = o
    C = {}; stk = []; done = set()
    def put(name, x):
        I, t = F[x]; J = []
        for j, y in enumerate(I):
            z, i = look(y); J.append(z)
            if i: t = flip(t, len(I), j)
        C[name] = ([ren.get(z, z) for z in J], t); stk.extend(z for z in J if z in F)
    for o in sorted(outs):
        x, i = look(o)
        if x == o or ren.get(x) == o: put(o, x); done.add(x)
        else:
            C[o] = ([ren.get(x, x)], INV if i else BUF)
            if x in F: stk.append(x)
    while stk:
        x = stk.pop()
        if x not in done: done.add(x); put(ren.get(x, x), x)
    return C
def rails(o, cells, tag, known):
    """into file o: each cell's output as two nets, <net><tag>_0 and <net><tag>_1: can it be 0, can it be 1. known: the inputs, one name for both sides"""
    nm = lambda b, v: '%s%s_%d' % (b, '' if b in known else tag, v)
    for x, (I, t) in cells.items():
        for v in (0, 1):
            rows = [j for j in range(1 << len(I)) if t >> j & 1 == v]
            o.write('.names %s %s\n' % (' '.join(nm(b, w) for b in I for w in (0, 1)) if rows else '', nm(x, v)))   # ABC refuses inputs without a row
            for j in rows: o.write(''.join('-1' if j >> (len(I) - 1 - i) & 1 else '1-' for i in range(len(I))) + ' 1\n')
def asknown(w, d, ins, outs, old, forms, may):
    """which of the forms have, for every mix of 0, 1 and unknown on the inputs `may`, no output that can be a value it could not be before"""
    known = set(ins); s = ''
    for i, C in enumerate(forms):
        with open('%s.x%d' % (w, i), 'w') as o:
            o.write('.model m\n.inputs %s\n.outputs bad\n' % ' '.join(b + '_0 ' + b + '_1' if b in may else b for b in ins))
            for b in ins:
                if b not in may: o.write('.names %s %s_0\n0 1\n.names %s %s_1\n1 1\n' % (b, b, b, b))
            rails(o, old, 'a', known); rails(o, C, 'b', known); E = []
            for x in outs:
                for v in (0, 1): E.append('e%s_%d' % (x, v)); o.write('.names %sa_%d %sb_%d %s\n01 1\n' % (x, v, x, v, E[-1]))
            V = sorted(may & known)
            for b in V: o.write('.names %s_0 %s_1 v%s\n00 0\n' % (b, b, b))
            # one net after the other, as long as each input that can be unknown is at least one of the two
            a = 'any'; o.write('.names any\n')
            for n, e in enumerate(E): o.write('.names %s %s any%d\n00 0\n' % (a, e, n)); a = 'any%d' % n
            for n, b in enumerate(V): o.write('.names %s v%s all%d\n11 1\n' % (a, b, n)); a = 'all%d' % n
            o.write('.names %s bad\n1 1\n.end\n' % a)
        s += 'read_blif %s.x%d\nstrash\niprove\n' % (w, i)
    open(w + '.xscr', 'w').write(s)
    try: r = subprocess.run([ABC, '-f', w + '.xscr'], cwd=d, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300).stdout.decode()
    except subprocess.TimeoutExpired: r = ''
    r = re.findall(r'UNSATISFIABLE|SATISFIABLE|UNDECIDED', r)
    for x in ['xscr'] + ['x%d' % i for i in range(len(forms))]: os.unlink('%s.%s' % (w, x))
    return [len(r) == len(forms) and x == 'UNSATISFIABLE' for x in r] if len(r) == len(forms) else [False] * len(forms)
def same(w, d, ins, outs, old, forms):
    """which of the forms, as they were read back, have the functions of the cells there are (ABC's cec)"""
    zero = dict.fromkeys(list(ins) + list(outs), 0.0); writeblif(w + '.y.blif', ins, outs, old, zero, zero); s = ''
    for i, C in enumerate(forms): writeblif('%s.y%d.blif' % (w, i), ins, outs, C, zero, zero); s += 'cec %s.y.blif %s.y%d.blif\n' % (w, w, i)
    open(w + '.yscr', 'w').write(s)
    try: r = subprocess.run([ABC, '-f', w + '.yscr'], cwd=d, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300).stdout.decode()
    except subprocess.TimeoutExpired: r = ''
    for x in ['y.blif', 'yscr'] + ['y%d.blif' % i for i in range(len(forms))]: os.unlink('%s.%s' % (w, x))
    r = re.findall(r'Networks are (equivalent|NOT EQUIVALENT|UNDECIDED)', r); return [x == 'equivalent' for x in r] if len(r) == len(forms) else [False] * len(forms)
def lag(cells, outs, arr, req):
    """how much later than it may one of the outputs is, by the delays ABC is given"""
    at = dict(arr)
    def t(x):
        if x not in at: at[x] = max([a + PIN[i] + .85 for i, a in enumerate(sorted((t(b) for b in cells[x][0]), reverse=True))] + [0.0])
        return at[x]
    return max(t(x) - req[x] for x in outs)
def job(a):
    """window k through every recipe: the forms that all price lists call cheaper, the best first"""
    k, d, ins, outs, cells, arr, req, may = a; w = '%s/%d' % (d, k); old = price(cells); so = set(outs); writeblif(w + '.blif', ins, outs, cells, arr, req); res = {}
    one = {x for x, (I, t) in cells.items() if len(I) < 2}
    s = ''.join('read_blif -n %s.blif\n%s\nwrite_blif %s.%d\n' % (w, c.replace('; ', '\n'), w, i) for i, c in enumerate(RECIPES.values())); open(w + '.scr', 'w').write(s)
    try: subprocess.run([ABC, '-f', w + '.scr'], cwd=d, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=300)
    except subprocess.TimeoutExpired: pass
    for i, r in enumerate(RECIPES):
        try: C = tidy(readblif('%s.%d' % (w, i)), so)
        except (OSError, IndexError, KeyError): continue
        if any(len(I) < 2 and x not in one for x, (I, t) in C.items()) or any(len(set(I)) < len(I) for I, t in C.values()): continue
        g = [x - y for x, y in zip(old, price(C))][:len(PRICES)]
        if min(g) >= -.02 and sum(g) / len(g) > .05: l = lag(C, outs, arr, req); res.setdefault((tuple(round(x, 3) for x in g), round(l, 1)), (sum(g) / len(g), r, C, l))
    for x in ['blif', 'scr'] + list(range(len(RECIPES))):
        try: os.unlink('%s.%s' % (w, x))
        except OSError: pass
    res = sorted(res.values(), key=lambda r: (-r[0], r[3])); now = max(lag(cells, outs, arr, req), 0.0) + .05; more = 2 if may else 0        # the best, and the best of those in time
    res = res[:ALTS + more] + [r for r in res[ALTS + more:] if r[3] <= now][:ALTS // 2 + more]; n = len(res)
    if res: res = [r for r, ok in zip(res, same(w, d, ins, outs, cells, [r[2] for r in res])) if ok]
    wrong = n - len(res); n = len(res)
    if may and res: res = [r for r, ok in zip(res, asknown(w, d, ins, outs, cells, [r[2] for r in res], may)) if ok]
    return k, [r[:3] for r in res], n, wrong
def windows(F, size, rnd, N, INSIDE=1.0, SHARED=.25, MORE=.1):
    """the cells in groups of up to `size`: from a cell on, always the neighbor that puts most nets inside the group (its own, if the group has all its
    readers; one it reads that only it still takes outside) and shares most of its inputs. INSIDE 0: the one with most in common, nets weighed by how few read them"""
    rd = collections.defaultdict(list); own = {f[2]: n for n, f in F.items()}; left = set(F); order = sorted(F); rnd.shuffle(order); W = []
    for n, (I, t, o) in F.items():
        for b in I: rd[b].append(n)
    readers = {o: len({r[0] for r in N.rd.get(o, ())}) + (o in N.asink) for o in own}
    for s in order:
        if s not in left: continue
        S = [s]; left.discard(s); score = collections.Counter(); n = s; s = {n}; nets = {*F[n][0], F[n][2]}; seen = collections.Counter(set(F[n][0]))
        while True:
            for b in F[n][0] + [F[n][2]]:
                rs = rd.get(b, ())
                if len(rs) > 24: continue
                w = 1.0 / (1 + len(rs)); m = own.get(b)
                if m in left: score[m] += w + (.3 if len(rs) == 1 else 0)
                for m in rs:
                    if m in left: score[m] += w
            if len(S) >= size: break
            for m in [m for m in score if m not in left]: del score[m]
            if not score: break
            top = sorted(score, key=lambda x: (-score[x], x))[:24 if INSIDE else 1]; best = None
            for m in top:
                I = set(F[m][0]); o = F[m][2]; v = .05 * score[m] + SHARED * (o in nets) + INSIDE * (0 < readers[o] <= seen[o])
                for b in I: v += (SHARED if b in nets else -MORE) + INSIDE * (own.get(b) in s and seen[b] + 1 >= readers[b])
                if best is None or v > best[0]: best = (v, m)
            n = best[1]; del score[n]; S.append(n); s.add(n); left.discard(n); seen.update(set(F[n][0])); nets |= {*F[n][0], F[n][2]}
        W.append(S)
    return W
class Rooms:
    """the estimate, what each net's ends could still bear, and which nets may not be later at all"""
    def __init__(self, N, hotfile):
        START, CK, LIMIT = hot(hotfile); self.N = N; L = Smooth(N, START, Smooth.COLD)
        # clocks HOT does not know (the bridge's 74 MHz, whose worst path had 1.9 ns to spare in the fits; audio, video): each on its own, and
        # none of its paths may get longer than its longest one is now and SLOW ns
        slow = {ck for name, ck, nets, n in ends(L)} - set(START)
        for ck in slow: START[ck] = 0.0
        self.L = L = Smooth(N, START, Smooth.COLD); longest = collections.defaultdict(float)
        for name, ck, nets, n in ends(L):
            if ck in slow and nets: longest[ck] = max(longest[ck], max(self.late(*x) for x in nets))
        self.ends = collections.defaultdict(list); self.cap = {}; there = set(); timed = set()
        by = collections.defaultdict(dict)                                           # {clock: {bus: limit}}: the bus at one in twenty from the lowest stands for those HOT does not name
        for name, ck, nets, n in ends(L):
            if name in LIMIT and '~' not in name: by[ck][name] = LIMIT[name][0]
        low = {ck: sorted(v.values())[len(v) // 20] for ck, v in by.items() if len(v) >= 20}
        for name, ck, nets, n in ends(L):
            timed |= {(n, b) for b, v, d in nets}
            if ck not in CK and ck not in slow:
                for b, v, d in nets: self.cap[b] = L.of(b)
                continue
            if not nets: continue
            reg = '~' not in name; last = max(self.late(*x) for x in nets); floor = low.get(ck, 0.0) if reg else 0.0; limit = LIMIT.of(N.cells[n]['ports']['q'][0] if reg else name, name, last, floor)
            if ck in slow: limit = longest[ck] + SLOW
            elif limit is None: limit = max(last + FREE, floor)                      # an end the placed netlists did not have
            if not reg:                                                              # the bits of a memory share its address and controls
                if (name, tuple(nets)) in there: continue
                there.add((name, tuple(nets)))
            for b, v, d in nets:
                off = last - self.late(b, v, d)
                if (b in N.drv or b in L.thru) and off < NEVER / 2: self.ends[b].append((limit - v - (off if reg and off < 2 else 0.0), d))
        for n, c in N.cells.items():
            if n in N.lc: continue
            for p, ss in c['ports'].items():
                for x in ss:
                    b = N.res(x)[0]
                    if b in N.drv and (n, b) not in timed and not (n in L.block and p in L.via[n]): self.cap[b] = L.of(b)
        for b in N.asink: self.cap[b] = L.of(b)
        self.far = {}                                                                # nets behind a start with no time
        for b0 in list(N.drv) + list(L.thru):
            stk = [b0]
            while stk:
                x = stk[-1]
                if x in self.far: stk.pop(); continue
                ins = L.ins(x)
                if ins is None: self.far[x] = L.of(x) < -NEVER / 2; stk.pop(); continue
                need = [i for p, i in ins if i not in CONST and i not in self.far]
                if need: stk.extend(need); continue
                self.far[x] = any(self.far[i] for p, i in ins if i not in CONST); stk.pop()
    def late(self, b, v, d): return self.L.of(b) + v + (0.0 if d and b in self.N.drv and len(self.N.rd.get(b, ())) == 1 else self.L.wire(b))
    def worth(self, b):
        if b not in self.ends: return 0.0
        t = self.L.of(b); w = t + self.L.wire(b); own = b in self.N.drv and len(self.N.rd.get(b, ())) == 1; return sum(risk(m - (t if d and own else w)) for m, d in self.ends[b])
    def tails(self):
        """for each net the longest way on from it, less how late it may end if ROOM ns are to be left there"""
        N, L, tail = self.N, self.L, {}
        for b0 in list(N.drv) + list(L.thru):
            stk = [b0]
            while stk:
                b = stk[-1]
                if b in tail: stk.pop(); continue
                rd = [(n, p) for n, p, i in N.rd.get(b, ()) if self.outs(n, p)]; need = [x for n, p in rd for x in self.outs(n, p) if x not in tail]
                if need: stk.extend(need); continue
                w = L.wire(b); own = b in N.drv and len(N.rd.get(b, ())) == 1; t = max([(0.0 if d and own else w) - (m - ROOM) for m, d in self.ends.get(b, ())] + [-self.cap[b] if b in self.cap else -NEVER])
                for n, p in rd:
                    d = w + L.THROUGH[N.cells[n]['type']] if n in L.block else w + .1 if N.pure(n) else .03 if p in ('cin', 'sharein') else w + CARRY_IN
                    for x in self.outs(n, p): t = max(t, tail[x] + d)
                tail[b] = t; stk.pop()
        return tail
    def outs(self, n, p):
        if n in self.N.lc: P = self.N.cells[n]['ports']; return [P[q][0] for q in LOUT if q in P]
        return self.L.block[n] if n in self.L.block and p in self.L.via[n] else []
def deepest(N, L, rtl):
    """{net: how late it may be by the estimate L} for deep.py to take the netlist against the RTL synthesis's: an end may have grown by twice
    its MORE, or end at three fifths of its clock's longest, less DEEP ns for what the steps after this one add"""
    A, B = Late(NL(rtl)), Late(N); a = deep.ends(A); top = collections.defaultdict(float); reg = {}; cap = {}; MORE = float(os.environ.get('NETOPT_DEEP', '1.5'))
    for (n, p, i), (t, ck) in a.items():
        top[ck] = max(top[ck], t)
        if A.N.cells[n]['type'] == 'dffeas': reg[n] = t
    def end(b, t, was, ck):
        if was is not None: cap[b] = min(cap.get(b, 1e9), L.of(b) + max(0.0, max(was + 2 * MORE, .6 * top[ck]) - DEEP - t))
    for n, c in N.cells.items():
        if c['type'] == 'dffeas' and n in B.need:
            for p, t in B.pins(n).items(): end(N.res(c['ports'][p][0])[0], t, reg.get(n), B.ck[n])
    for (n, p, i), (t, ck) in deep.ends(B).items():
        if N.cells[n]['type'] != 'dffeas': end(N.res(N.cells[n]['ports'][p][i])[0], t, a.get((n, p, i), (None,))[0], ck)
    return cap
class Model:
    """the netlist, with changes that can be taken back"""
    def __init__(self, G, R): self.G = G; self.N = G.N; self.R = R; self.kinds = {'split': set(), 'new': set()}; self.was = set(G.N.cells); self.idx = 0
    def known(self, new):
        """cells {cell: (record, function)} are in: which of their nets can be unknown in the path check"""
        may = self.G.may; todo = {c['ports']['combout'][0]: f[0] for c, f in new.values()}
        while True:
            more = {b for b, I in todo.items() if b not in may and any(x in may for x in I)}
            if not more: return any(b in may for I in todo.values() for b in I)
            may |= more
    def take(self, n):
        N = self.N; c = N.cells.pop(n); N.lc.discard(n); P = c['ports']; del N.drv[P['combout'][0]]
        for p in DIN:
            if p in P: N.rd[N.res(P[p][0])[0]].discard((n, p, 0))
        return c, self.G.F.pop(n)
    def put(self, n, c, f):
        N = self.N; N.cells[n] = c; N.lc.add(n); P = c['ports']; N.drv[P['combout'][0]] = (n, 'combout'); self.G.F[n] = f
        for p in DIN:
            if p in P: N.rd[N.res(P[p][0])[0]].add((n, p, 0))
    def swap(self, S, new):
        """cells S out, new {cell: (record, function)} in: (how much more risk, what undo() needs); no risk given: a net got later that may not"""
        N, R, L = self.N, self.R, self.R.L; at = L.at; cap = R.cap; log = {}; old = {}
        near = {b for n in S for b in self.G.F[n][0]} | {b for c, f in new.values() for b in f[0]} | {N.cells[n]['ports']['combout'][0] for n in S}
        cnt = {b: len(N.rd.get(b, ())) for b in near}; was = {b: R.worth(b) for b in near}
        for n in S: old[n] = self.take(n)
        for n, (c, f) in new.items(): self.put(n, c, f)
        nets = {c['ports']['combout'][0] for c, f in new.values()}; ok = True
        for b in nets | {c['ports']['combout'][0] for c, f in old.values()}: log[b] = at.pop(b, None)
        for b in nets: L.ready(b)
        stk = [b for b in nets if log[b] is None or abs(at[b] - log[b]) > 5e-3] + [b for b in near - nets if len(N.rd.get(b, ())) != cnt[b] and b in at]
        for b in nets:
            if at[b] > cap.get(b, 1e9) + .01: ok = False
        while stk and ok:
            b = stk.pop()
            for n, p, i in list(N.rd.get(b, ())):
                for x in R.outs(n, p):
                    t = at[x]; w = R.worth(x) if x not in was else 0.0; del at[x]; L.ready(x)
                    if abs(at[x] - t) < 5e-3: at[x] = t; continue
                    log.setdefault(x, t); was.setdefault(x, w); stk.append(x)
                    if at[x] > cap.get(x, 1e9) + .01: ok = False
        return (sum(R.worth(b) for b in was if b in at) - sum(was.values()) if ok else None), (old, list(new), log)
    def undo(self, u):
        old, new, log = u
        for n in new: self.take(n)
        for n, (c, f) in old.items(): self.put(n, c, f)
        for b, a in log.items():
            if a is None: self.R.L.at.pop(b, None)
            else: self.R.L.at[b] = a
def behind(N, o, nets):
    """does the logic of one of the nets read net o?"""
    seen = set(); stk = list(nets)
    while stk:
        b = stk.pop()
        if b == o: return True
        if b in seen or b not in N.drv: continue
        seen.add(b); stk += [N.res(x)[0] for p, ss in N.cells[N.drv[b][0]]['ports'].items() if p not in LOUT for x in ss]
    return False
def splits(G, M, st, stay, got):
    """one round of resplit.py: two or three cells of one function split again at other places, or on an existing cell. Its search and its proof of
    what is known, but the prices and the rule for time are the ones here. How many cones, how many with a cheaper form, the risk they add"""
    N, R = G.N, M.R; nl, resplit.NL = resplit.NL, lambda x: x; H = Net(N); resplit.NL = nl                # (its levels and its library for the netlist as it is now)
    H.may, H.fixed = G.may, G.fixed; H.library(); resplit._NET = H; resplit.PRICE = [MEAN[4] - 4 * WIRE] + [MEAN[k] - k * WIRE for k in (5, 6, 7)]; resplit.WIRE = WIRE; logic = set(N.drv)
    jobs = [S for n in sorted(G.F) if not stay(n) for S in H.cones(n) if (len(S) > 1 or len(G.F[n][0]) > 2) and not any(map(stay, S))]
    with multiprocessing.get_context('fork').Pool(int(os.environ.get('NETOPT_WORKERS', '4'))) as pool: res = [r for r in pool.imap(resplit._one, jobs, chunksize=64) if r is not None]
    res.sort(key=lambda r: (-round(r[0], 6), r[1])); dirty = set(); more = 0.0; made = set()
    for gain, S, (c, refs, t, cells), leaf in res:
        if any(m in dirty or m not in N.cells for m in S) or not all(G.inner(m, S) for m in S[1:]): continue
        o = G.out(S[0]); own = {b for m in S for b in G.F[m][0]}; used = {b for _, rs, _ in cells + [(0, refs, t)] for b in rs if not isinstance(b, int)}
        if any(N.drv.get(b, (None,))[0] in dirty for b in used - own) or any(b in logic and b not in N.drv for b in used): continue        # a cell it needs has changed or is gone
        if behind(N, o, used - own): st['split forms with a loop'] += 1; continue
        path = S[0].rsplit('|', 1)[0] if '|' in S[0] else ''; name = {}; new = {}
        for y, rs, a in list(reversed(cells)) + [(None, refs, t)]:
            nets = [name.get(b, b) for b in rs]; net = o
            while y is not None:
                net = (path + '|' if path else '') + 'netopt_x%d' % M.idx; M.idx += 1
                if net not in N.drv and net not in N.alias and not N.rd.get(net) and net + '_I' not in N.cells: break
            name[y] = net; new[S[0] if y is None else net + '_I'] = ({'type': LC, 'ports': {**{p: [b] for p, b in zip(DIN, nets)}, 'combout': [net]}, 'params': {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': hexmask(a, len(nets))}}, (nets, a))
        p0 = price({m: G.F[m] for m in S}); p1 = price({m: f for m, (x, f) in new.items()}); g = [x - y for x, y in zip(p0, p1)][:len(PRICES)]; gain = sum(g) / len(g)
        if gain < .05 or min(g) < -.02: continue
        dr, u = M.swap(S, new)
        if dr is None or dr > RISK * gain: M.undo(u); st['split forms with a net later that may not be' if dr is None else 'split forms not worth the longer paths'] += 1; st['  ALMs in the split forms not taken'] += gain; continue
        dirty |= set(S) | set(new); more += dr; made.add(S[0]); st['cones split again'] += 1; st['  of them with an existing cell'] += bool(used - own); M.known(new)
        for n in new: M.kinds['split' if n in M.was else 'new'].add(n)
        for i in range(len(got)): got[i] += p0[i] - p1[i]
    return len(jobs), len(res), more
def main(argv):
    t0 = time.time(); G = Net(argv[1]); N = G.N; R = Rooms(N, argv[6]); L = R.L; M = Model(G, R); st = collections.Counter(); got = [0.0] * (len(PRICES) + 1); n0 = len(N.lc); idx = 0; more = 0.0
    if argv[4] != '-': G.may, G.fixed = unknowns(argv[1], argv[4], argv[5])
    if len(argv) > 7:
        for b, m in deepest(N, L, argv[7]).items(): R.cap[b] = min(R.cap.get(b, 1e9), m)
    first = sum(map(R.worth, R.ends)); far = lambda b: R.far[b] if b in R.far else L.of(b) < -NEVER / 2
    why = lambda n: 'one input or seven' if not 2 <= len(G.F[n][0]) <= 6 else 'behind a clear or a pin' if G.out(n) in G.fixed else 'no time known' if any(map(far, G.F[n][0])) else None
    leave = {n: why(n) for n in G.F}; stay = lambda n: leave.get(n) is not None
    print('%d plain cells; that stay as they are: %s; risk of all ends %.1f; %.0fs' % (len(G.F), dict(collections.Counter(x for x in leave.values() if x)), first, time.time() - t0)); sys.stdout.flush()
    tmp = tempfile.mkdtemp(dir=os.path.dirname(os.path.abspath(argv[3]))); libs(tmp)
    try:
        for j, size in enumerate(ROUNDS):
            if size == 's':
                was = list(got); n, k, r = splits(G, M, st, lambda n: leave.get(n) not in (None, 'one input or seven'), got); more += r
                print('round %d, cones split again: %d, %d with a cheaper form; ALMs by the prices %s; %d cells; risk %+.1f; %.0fs' % (j + 1, n, k, ' '.join('%.0f' % (a - b) for a, b in zip(got, was)), len(N.lc), more, time.time() - t0)); sys.stdout.flush(); continue
            loose = size[0] == 'a'; size = int(size.lstrip('a'))
            F = {n: (f[0], f[1], G.out(n)) for n, f in G.F.items() if not stay(n)}; W = windows(F, size, random.Random(j + 1), N, INSIDE=0.0 if loose else 1.0); jobs = []; names = {}; order = arrival(N); tail = R.tails(); was = list(got); tried = 0
            for k, S in enumerate(W):
                if len(S) < 2: continue
                s = set(S); own = {F[n][2] for n in S}; ix = {}; ins = []
                def nm(b): return ix.setdefault(b, 'n%d' % len(ix))
                for n in S:
                    for b in F[n][0]:
                        if b not in own and b not in ix: ins.append(nm(b))
                outs = [F[n][2] for n in S if F[n][2] in N.asink or any(r[0] not in s for r in N.rd.get(F[n][2], ()))]; names[k] = ix
                jobs.append((k, tmp, ins, [nm(b) for b in outs], {nm(F[n][2]): ([nm(b) for b in F[n][0]], F[n][1]) for n in S}, {ix[b]: max(L.of(b), 0.0) for b in ix if b not in own}, {ix[b]: max(L.of(b), -tail.get(b, -NEVER)) for b in outs}, {ix[b] for b in ix if b not in own and b in G.may}))
            with multiprocessing.get_context('fork').Pool(int(os.environ.get('NETOPT_WORKERS', '4'))) as pool: res = [r for r in pool.imap_unordered(job, jobs, chunksize=4)]
            st['forms with another function'] += sum(r[3] for r in res); st['windows without a form that is known where it was'] += sum(1 for r in res if r[2] and not r[1]); res = [r for r in res if r[1]]
            for k, alts, _, _ in sorted(res, key=lambda r: (-round(r[1][0][0], 6), r[0])):
                S = W[k]; back = {v: b for b, v in names[k].items()}; old = {F[n][2]: n for n in S}
                def support(C):
                    memo = {}
                    def sup(x):
                        if x not in C: return frozenset((x,))
                        if x not in memo: memo[x] = frozenset().union(*(sup(y) for y in C[x][0])) if C[x][0] else frozenset()
                        return memo[x]
                    return sup
                before = support({b: F[n][:2] for b, n in old.items()})
                best = None
                for gain, r, C in alts:
                    # no loop: whatever an output depends on now it depended on before, or is ready sooner than it was
                    after = support(C)
                    if any(back[y] not in before(back[x]) and order.get(back[y], 0.0) >= order.get(back[x], 0.0) - 1e-9 for x in C if back.get(x) in old for y in after(x)): st['forms with a loop'] += 1; continue
                    new = {}; name = {}
                    for x in C:
                        if back.get(x) in old: name[x] = back[x]; continue
                        path = S[0].rsplit('|', 1)[0] if '|' in S[0] else ''
                        while True:
                            net = (path + '|' if path else '') + 'netopt_w%d' % idx; idx += 1
                            if net not in N.drv and net not in N.alias and not N.rd.get(net) and net + '_I' not in N.cells: break
                        name[x] = net
                    for x, (I, t) in C.items():
                        o = name[x]; nets = [name.get(y) or back[y] for y in I]; inst = old.get(o, o + '_I')
                        new[inst] = ({'type': LC, 'ports': {**{p: [b] for p, b in zip(DIN, nets)}, 'combout': [o]}, 'params': {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': hexmask(t, len(nets))}}, (nets, t))
                    dr, u = M.swap(S, new); M.undo(u); tried += 1
                    if dr is None: st['forms with a net later that may not be'] += 1; continue
                    if dr > RISK * gain: st['forms not worth the longer paths'] += 1; continue
                    if best is None or gain - dr / RISK > best[0]: best = (gain - max(dr, -RISK * gain) / RISK, r, new, dr)
                if best is None: st['windows without a form that can be taken'] += 1; st['  ALMs in them'] += alts[0][0]; continue
                p0 = price({n: G.F[n] for n in S}); p1 = price({n: f for n, (c, f) in best[2].items()}); M.swap(S, best[2]); st['windows ' + best[1]] += 1
                for n in best[2]: M.kinds['split' if n in M.was else 'new'].add(n)
                st['  of them with an input that can be unknown'] += M.known(best[2]); more += best[3]
                for i in range(len(got)): got[i] += p0[i] - p1[i]
            print('round %d, windows of up to %d cells: %d, %d with a smaller form; ALMs by the prices %s; %d cells; risk %+.1f; %.0fs' % (j + 1, size, len(jobs), len(res), ' '.join('%.0f' % (a - b) for a, b in zip(got, was)), len(N.lc), more, time.time() - t0)); sys.stdout.flush()
    finally: shutil.rmtree(tmp)
    N.loopcheck()
    for k in sorted(st): print('%8.1f  %s' % (st[k], k))
    print(emit(N, argv[1], argv[2], argv[3]))
    pickle.dump({k: sorted(n for n in v if n in N.cells) for k, v in M.kinds.items()}, open(argv[3] + '.kinds', 'wb'))      # for mutants.py
    print('mapped again: logic cells %d -> %d, ALMs by halves / by Quartus / whole ones -%s; risk of the ends %.1f -> %.1f' % (n0, len(N.lc), ' / -'.join('%.0f' % x for x in got), first, sum(map(R.worth, R.ends))))
if __name__ == '__main__': main(sys.argv)
