#!/usr/bin/env python3
"""hotlist.py LOG=PLACED.pkl ... [NET.pkl] > hot.txt: which registers and which inputs of RAM and DSP blocks are short of time in
placed fits, for sooner.py. LOG is a fit's timing_endpoints.log (build_ds.sh leaves it with every fit), PLACED.pkl the
netlist (vqm.py) that fit placed. With NET.pkl, the netlist the list is for, only fits count for a register in which it had
the data cell and the controls it has there; where those are fewer than HOT_WORST, the fits in which the estimate was closest
to what it says there.

What the estimate of the delays (late.py's, as sooner.py uses it) says an end needs, and what it needed in a fit, differ from
bus to bus by several ns: the fitter gives the paths it finds long the short wires. But they differ by the same for all
bits of a bus (0.2 ns between the bits, 0.45 ns between six fits). So one number for each bus, or port of a block, says how
late the estimate may find a bit before that bit is short of time in a fit: its limit, the estimate and the slack of
the fit, the mean over the bits; of each bit's fits the HOT_WORST (3) worst count, and it takes at least that many. Where the
bits differ by more than HOT_SPREAD (0.5) ns (some have a constraint of their own) each has its line.
A line for each: the room by the estimate (the limit less what it says in NET.pkl, at the cold corner: see Smooth), the limit, the
number of bits, the name without the bit. Lines up to HOT_CUT (3) ns of room.

`free ESTIMATE NAME`: ends of that bus or port that no fit listed (the log goes to 3.7 ns of slack) or that it listed with two clocks only; the latest
of them, by the estimate of the netlist that was placed. That is what such an end may be measured against: once the RTL has made it later, it no longer
has all that room. Ends earlier than HOT_FREE (10) ns have no line.

The clocks. The main clock is the one most paths end at. A path that starts at another clock in step with it starts at some
other time: `clock START INVERTED NAME` says how long after the main clock's edge, by the relation the reports give (for a
clock of its own rate that of its own paths, else of its paths to the main clock; the other edge half a period later).
`start START BLOCK~port` is the same for the outputs of a block with another relation than its clock's. Paths with yet other
relations and clocks that no path to the main clock is timed from do not count."""
import sys, os, re, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, DIN, CONST
from sooner import Smooth, ends, bus, NEVER
CUT, WORST, SPREAD = float(os.environ.get('HOT_CUT', '3')), int(os.environ.get('HOT_WORST', '3')), float(os.environ.get('HOT_SPREAD', '.5'))
FREE = float(os.environ.get('HOT_FREE', '10'))
DOUBLE = re.compile(r'~(DUPLICATE|_Duplicate_\d+)$')
def rows(f):
    """[(slack, from, to, launch clock, latch clock, relation)]; a register the fitter doubled is one"""
    for l in open(f, errors='replace'):
        c = [x.strip() for x in l.split(';')[1:-1]]
        if len(c) >= 6 and re.match(r'^-?\d+\.\d+$', c[0]): yield float(c[0]), DOUBLE.sub('', c[1]), DOUBLE.sub('', c[2]), c[3], c[4], float(c[5])
def reported(n):
    """the netlist's name as the timing report has it: [3] of an instance is _3"""
    h, x, t = n.rpartition('|'); return re.sub(r'\[(\d+)\]', r'_\1', h) + x + t
# the timing report's name for a block's register: the netlist's port
PORT = ((r'port([ab])_address|PORT_([AB])_ADDRESS(?!_STALL)|OBSERVABLEPORT([AB])ADDRESS', 'port%saddr'), (r'port([ab])_datain|PORT_([AB])_DATA_?IN|OBSERVABLEPORT([AB])DATAIN', 'port%sdatain'),
        (r'port([ab])_we|PORT_([AB])_WRITE_ENABLE', 'port%swe'), (r'port([ab])_re|PORT_([AB])_READ_ENABLE', 'port%sre'), (r'port([ab])_byte|PORT_([AB])_BYTE', 'port%sbyteenamasks'),
        (r'port([ab])_addr\w*stall|PORT_([AB])_ADDRESS_STALL', 'port%saddrstall'), (r'OBSERVABLEVIRTUALENA', 'ena0'))
def port(k):
    for pat, p in PORT:
        m = re.match(pat, k)
        if m: return p % next(x for x in m.groups() if x).lower() if '%' in p else p
class Netlist:
    def __init__(self, f):
        self.N = N = NL(f); self.regs = {reported(c['ports']['q'][0]): n for n, c in N.cells.items() if c['type'] == 'dffeas'}; self.inst = {reported(n[:-2] if n.endswith('~I') else n): n for n, c in N.cells.items() if c['type'] in ('cyclonev_ram_block', 'cyclonev_mlab_cell', 'cyclonev_mac')}
    def node(self, t):
        """(cell, port; None: a register) of the report's node t, or None"""
        if t in self.regs: return self.regs[t], None
        h, _, k = t.rpartition('~'); p = port(k)
        return (self.inst[h], p) if h in self.inst and p else None
    def clock(self, e):
        """the clock (net, inverted) of node e"""
        N = self.N; n, p = e; P, c = N.cells[n]['ports'], N.cells[n]; k = 'clk' if p is None else 'clk%d' % int(p.startswith('portb') and c['params'].get('port_b_address_clock') == 'clock1')
        if k not in P: return None
        b, i = N.res(P[k][0]); return b, bool(i)
    def table(self, START, CK, cold=0.0):
        """{(cell, port; None: a register): (name for the list, the estimate)}"""
        self.L = L = Smooth(self.N, START, cold); N = self.N; self.E = {}
        for name, ck, nets, n in ends(L):
            if not nets or ck not in CK: continue
            t = max(L.of(b) + v + (0.0 if d and b in N.drv and len(N.rd.get(b, ())) == 1 else L.wire(b)) for b, v, d in nets)
            k = n, None if '~' not in name else name.rpartition('~')[2]
            if t > -NEVER / 2: self.E[k] = name, max(t, self.E.get(k, (name, t))[1])      # (each data bit of a block's port is an end of its own)
    def own(self, n):
        """what drives the register's inputs; for its data the cell's own inputs"""
        N = self.N; P = N.cells[n]['ports']; pin = {p: N.res(P[p][0]) for p in ('d', 'asdata', 'sload', 'sclr', 'ena') if p in P and N.res(P[p][0])[0] not in CONST}; d = N.drv.get(pin.get('d', ('',))[0])
        if d is not None and N.pure(d[0]): pin['d'] = tuple(sorted(N.res(N.cells[d[0]]['ports'][p][0])[0] for p in DIN if p in N.cells[d[0]]['ports']))
        return pin
def clocks(fits):
    """(START, the clocks whose registers count, {a report's clock: start}, period): from all rows"""
    name = collections.defaultdict(collections.Counter); rel = collections.defaultdict(collections.Counter); most = collections.Counter(); fam = collections.defaultdict(collections.Counter)
    for R, X in fits:
        for s, a, b, ca, cb, r in R:
            rel[ca, cb][r] += 1; most[cb] += 1
            for t, k in ((a, ca), (b, cb)):
                e = X.node(t); c = X.clock(e) if e else None
                if c: name[k][c[0]] += 1
    main = most.most_common(1)[0][0]; T = rel[main, main].most_common(1)[0][0]; at = {main: 0.0}
    for ca, cb in rel:
        if cb == main and ca != main: at[ca] = T - rel.get((ca, ca), rel[ca, cb]).most_common(1)[0][0]
    START = {}; net = {k: name[k].most_common(1)[0][0] for k in at if name[k]}
    for k, b in net.items(): START[b, False] = at[k]; START[b, True] = at[k] + T / 2
    for R, X in fits:
        for s, a, b, ca, cb, r in R:
            e = X.node(a)
            if cb == main and e and e[1] and ca in net and not X.clock(e)[1]: fam[bus(e[0]) + '~' + e[1][:5]][round(T - r, 2), abs(T - at[ca] - r) < .02] += 1
    for f, c in fam.items():
        (t, same), n = c.most_common(1)[0]
        if not same: START[f] = t
    return START, {(net[main], False)} | {(net[k], False) for k in net if (k, k) in rel}, at, T
def slack(R, X, START, at, T):
    """{end: its least slack in one fit}, over the paths of the relation expected; how many rows had no name, how many another relation; {end: its least slack of any relation}"""
    least = {}; away = other = 0; there = {}
    for s, a, b, ca, cb, r in R:
        e, f = X.node(b), X.node(a)
        if e is None or e not in X.E: away += 1; continue
        there[e] = min(s, there.get(e, 99.0))
        if cb not in at or ca not in at or abs(T - (START.get(bus(f[0]) + '~' + f[1][:5], at[ca]) if f and f[1] else at[ca]) - r) > .02: other += 1; continue
        least[e] = min(s, least.get(e, 99.0))
    return least, away, other, there
def bit(X, e): return X.N.cells[e[0]]['ports']['q'][0] if e[1] is None else '%s~%s' % e
def unlisted(fits, lines):
    """{bus or port: the latest of its ends that no fit listed} from [(ends listed, those with the relation expected, netlist)]. An end listed with
    other relations only (two clocks) counts too, less what it had under CUT ns of slack, and one with more room than the LINES of the list go to"""
    seen = {bit(X, e) for there, S, X in fits for e in S}; out = {}; least = collections.defaultdict(lambda: 99.0)
    for there, S, X in fits:
        for e, s in there.items(): least[id(X), e] = min(s, least[id(X), e])
    for X in {id(X): X for there, S, X in fits}.values():
        for e, (name, est) in X.E.items():
            b = bit(X, e)
            if b not in lines and not (b in seen and name in lines): out[name] = max(est + min(least[id(X), e], CUT) - CUT, out.get(name, 0.0))
    return out
def limits(fits, new):
    """[(room, limit, bits, name)] from [(least slack of each end, netlist)]"""
    got = collections.defaultdict(lambda: collections.defaultdict(list)); now = {}
    for S, X in fits:
        for e, s in S.items():
            b = bit(X, e); name, est = X.E[e]; there = new and new.E.get(e); now[b] = there[1] if there else max(est, now.get(b, 0.0))
            same = new is None or X is new or there is not None and (e[1] is not None or X.own(e[0]) == new.own(e[0]))
            got[name][b].append((not same, 0.0 if same else abs(est - now[b]), est + s))
    out = []
    for name, bits in got.items():
        v = {}
        for b, x in bits.items():
            x.sort(); k = sum(not y[0] for y in x); x = sorted(y[2] for y in (x[:k] if k >= WORST else x[:WORST]))[:WORST]
            if len(x) == WORST: v[b] = sum(x) / WORST
        if not v: continue
        if max(v.values()) - min(v.values()) > 2 * SPREAD and '~' not in name: out += [(x - now[b], x, 1, b) for b, x in v.items()]
        else: x = sum(v.values()) / len(v); out.append((x - max(now[b] for b in v), x, len(v), name))
    return sorted(out)
def main(argv):
    new = Netlist(argv.pop()) if '=' not in argv[-1] else None; seen = {}; fits = []
    for a in argv[1:]:
        log, _, pkl = a.partition('=')
        if pkl not in seen: seen[pkl] = Netlist(pkl)
        fits.append((list(rows(log)), seen[pkl], log))
    START, CK, at, T = clocks([x[:2] for x in fits]); res = []; every = []
    for X in seen.values(): X.table(START, CK)
    if new: new.table(START, CK, Smooth.COLD)
    for R, X, log in fits:
        S, away, other, there = slack(R, X, START, at, T); res.append((S, X)); every.append((there, S, X))
        print('%s: %d ends; %d without a name in the netlist, %d with another relation' % (os.path.basename(os.path.dirname(log)) or log, len(S), away, other), file=sys.stderr)
    for k, t in sorted(START.items(), key=str): print('clock %6.2f %d %s' % (t, k[1], k[0]) if isinstance(k, tuple) else 'start %6.2f %s' % (t, k))
    lines = [r for r in limits(res, new) if r[0] <= CUT]
    for r in lines: print('%6.2f %6.2f %4d  %s' % r)
    for X in seen.values(): X.table(START, CK, Smooth.COLD)                        # (as the steps that read the list estimate)
    for name, est in sorted(unlisted(every, {r[3] for r in lines}).items(), key=lambda x: (-x[1], x[0])):
        if est >= FREE: print('free %6.2f %s' % (est, name))
if __name__ == '__main__': main(sys.argv)
