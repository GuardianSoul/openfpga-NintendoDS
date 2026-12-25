#!/usr/bin/env python3
"""Paths the timing analysis does not hold to one clock: are they as safe in the netlist as after the RTL synthesis?

xrob.py RTL.pkl NET.pkl EXC.txt OUT [ZEROS] [PAIRS.pkl] [SETTLE.pkl]

The equivalence proofs say every register gets the same value on every clock when all logic has settled. Three kinds
of path are not held to that by the timing analysis, and there the way the logic is built matters, not only its
function:
  - paths a constraint relaxes or cuts (EXC.txt, written by the constraints view from the timing analyzer: every
    set_multicycle_path, set_false_path, set_max_delay, set_min_delay and set_clock_groups with its launch and
    capture objects by name, and every clock with its source): the capture register must ignore the launch
    register on the clocks in between, or whenever it changes;
  - paths from an input pin, from a PLL's status output, or between clocks no constraint relates;
  - asynchronous inputs of registers and memories (clear, preset, load) and pins driven through logic: a glitch
    there acts at once.
For the first two, every capture pin is evaluated in both netlists with three values (0, 1, unknown). Each of the
launch points just named is either settled at this capture edge, and then has its value, or still changing, and then
is unknown; which of the two is a free choice for each launch point by itself, so every mix of settled and changing
launch points is a case (a bus captured from another clock while a second signal of that clock changes, a request
register that keeps its value while its neighbors load). Every other register, memory output and DSP output is a
variable, and a cell's output is known only where it is the same for every value of its unknown inputs (a logic cell
whose table gives the same value for all of them does not glitch; an arithmetic cell is evaluated through its two
tables, its sum and its carry). The netlist passes where, in every such case, a register keeps or takes a known value
wherever it does after the RTL synthesis (the register as a whole, ena ? (sclr ? 0 : sload ? asdata : d) : q: enable
known 0, or the selected data known), and a memory's or DSP block's pin is known wherever it is after the RTL
synthesis (but not a write port's data and address where its write enable is known 0).
SETTLE.pkl (settle.py) names, for the launch registers of a two-clock path within one clock, registers whose value
proves that none of them changed at the edge before (the fabric's io_go2, the ARM7's phase): in the states with such a
value nothing of that constraint is still changing. A cell behind such a path is checked in the other states with all
its launch points free, and, when it also reads other relaxed launch points, in every state with these settled.
States the proofs of the route exclude (registers proven 0: ZEROS, the route's zero.pkl; pairs never 1 together:
PAIRS.pkl) are excluded here as well.
A register that fails in the states without a witness passes when the value it takes there is never read: with the
registers that are constant after such an edge at their values and this one unknown, every pin that reads it at the
next edge is known all the same, and it is loaded again there (the ARM7's result register, loaded in the phase after
which its flags' enables are 0).
Logic that is cell for cell the same in both netlists (the same structure hash down to the launch points) is not
evaluated: it is one variable where it reads no relaxed launch point, and one three-valued variable (unknown, 0 or 1;
the same one in both netlists) where it does. That only adds cases, so a pin that passes with such variables passes;
when a pin fails with them in the failing condition, they are opened and the pin is evaluated again, so a reported
failure is a state of registers, memory outputs and DSP outputs only.
A cell whose evaluation goes over the size limit is tried again with another variable order, and then with the
nets that have the same name and a logic cell behind them in both netlists compared on the way up (the cells of a
carry chain keep their names): a net that is known in the netlist wherever it is after the RTL synthesis, with the
same value, becomes one three-valued variable for the logic above it in both. That is sound because the netlist's
net is at least as known as the variable, and three-valued evaluation never gets less known when an input gets
more known.
A cell over the size limit goes to ABC first (aigcec.py), with every cell behind it opened: "can be 1" and "can be 0"
of every net are then two functions of the launch points as and-inverter networks, and the SAT solver shows that no
state fails, or that one does.
A launch point is relaxed for a capture cell when: it is an input pin or has no clock the constraints know; its
clock and the capture clock are in different groups of one set_clock_groups; a set_false_path, set_max_delay or
set_min_delay names the pair; or the most specific set_multicycle_path naming the pair (objects before clocks)
moves the hold check (-hold 1 beside -setup 2: the data may arrive anywhere in two clocks, so one capture edge
falls inside that window; -setup N alone keeps the window at one clock). Otherwise the timing analysis holds the path
to one clock and the launch point is a variable.
For the third kind the logic cone must be cell for cell the one of the RTL synthesis.
OUT gets every failing pin (cell, port, index, reason), one per line, for restore.py. Exit 1 when any pin fails.
Pins of memory and DSP blocks with the same nets behind them are one evaluation, and all of them are listed.
NETOPT_XROB_LIMIT: the size limit of one evaluation (400,000 nodes; a cell over it in every way is tried again with ten
times as many, and a pin over that counts as failing: not decided).
NETOPT_WORKERS (4): processes for the cells that are evaluated alone; the result does not depend on their number.
NETOPT_XROB_ONLY=CELL: only that cell's pins (mutants.py). NETOPT_XROB_TRACE=1, NETOPT_XROB_SHOW=TEXT: each cell
evaluated again, and for a failing cell whose name has TEXT every pin in both netlists at the failing state."""
import sys, os, re, pickle, collections, hashlib, time
sys.setrecursionlimit(1000000)
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, BDD, Over, LOUT, LC, CONST, OUTS, DIN, local_tt
from aigcec import AIG, cec
ASYNC_PORTS = {'dffeas': ('clrn', 'prn', 'aload'), 'cyclonev_ram_block': ('clr0', 'clr1'), 'cyclonev_mlab_cell': ('clr',),
               'cyclonev_mac': ('aclr',)}
CLOCK_PORTS = ('clk', 'clk0', 'clk1')
def base(cell): return cell[:-2] if cell.endswith('~I') else cell
def readzeros(path):
    """the output nets of the registers proven 0 (the route's zero.pkl, or a text file with one cell name per line)"""
    if path in (None, '', '-') or not os.path.exists(path): return []
    names = pickle.load(open(path, 'rb')) if path.endswith('.pkl') else [l.split()[0] for l in open(path) if l.strip()]
    return [base(n) for n in names]
class Side:
    def __init__(self, pkl, zeros=()):
        N = self.N = NL(pkl); self.zeros = set(zeros); self.drvany = {}; self.kind = {}; self.hm = {}
        for n, c in N.cells.items():
            t = c['type']
            if t == LC: continue
            for q in OUTS.get(t, ()):
                for s in c['ports'].get(q, ()): self.drvany[N.res(s)[0]] = (n, q)
    def ck(self, c, p, i=0):
        return self.N.res(c['ports'][p][i])[0] if p in c['ports'] and len(c['ports'][p]) > i else None
    def launch(self, b):
        """what drives a net no logic cell drives: (kind, clock, cell)"""
        k = self.kind.get(b)
        if k is None:
            e = self.drvany.get(b)
            if e is None: k = ('free', None, None) if '_unconnected_wire_' in b else ('async', None, None)
            else:
                c = self.N.cells[e[0]]; t = c['type']
                if t == 'dffeas': k = ('zero', None, None) if b in self.zeros else ('reg', self.ck(c, 'clk'), None)
                elif t == 'cyclonev_ram_block':
                    cb = 'clk1' if c['params'].get('port_b_address_clock', 'clock1') == 'clock1' else 'clk0'
                    k = ('reg', self.ck(c, 'clk0' if e[1] == 'portadataout' else cb) or self.ck(c, 'clk0'), None)
                elif t == 'cyclonev_mlab_cell': k = ('mlab', self.ck(c, 'clk0'), e[0])
                elif t == 'cyclonev_mac':
                    if c['params'].get('output_clock', 'NONE').upper() != 'NONE': k = ('reg', self.ck(c, 'clk'), None)
                    else: k = ('dsp', None, e[0])
                else: k = ('async', None, None)
            self.kind[b] = k
        return k
    def through(self, k):
        """the input nets a memory's or DSP block's output depends on without a clock"""
        c = self.N.cells[k[2]]
        if k[0] == 'mlab': return list(c['ports'].get('portbaddr', ()))
        return [s for p, ss in c['ports'].items() if p not in OUTS['cyclonev_mac'] and not p.startswith(('clk', 'ena', 'aclr')) for s in ss]
    def cone(self, net):
        """(structure hash, launch points) of the logic behind a net"""
        b, inv = self.N.res(net)
        if b in CONST: return ('C%d' % (CONST[b] ^ inv), frozenset())
        r = self.hm.get(b)
        if r is None:
            self.hm[b] = ('LOOP', frozenset()); d = self.N.drv.get(b)
            if d is not None:
                c = self.N.cells[d[0]]; P = c['params']
                parts = [d[1], P.get('lut_mask'), P.get('extended_lut'), P.get('shared_arith')]; ln = set()
                for q in sorted(c['ports']):
                    if q in LOUT: continue
                    for s in c['ports'][q]:
                        h, l = self.cone(s); parts.append(q + '=' + h); ln |= l
            else:
                k = self.launch(b); parts = ['L:' + b]; ln = {b}
                if k[0] in ('mlab', 'dsp'):
                    for s in self.through(k):
                        h, l = self.cone(s); parts.append(h); ln |= l
            r = self.hm[b] = (hashlib.md5('|'.join(map(str, parts)).encode()).hexdigest(), frozenset(ln))
        return (r[0] + ('~' if inv else ''), r[1])
    def pins(self):
        """capture pins: (cell, port, index) -> (net, class, capture clock); class 'sync', 'async' or 'pad'"""
        out = {}
        for n, c in self.N.cells.items():
            t = c['type']
            if t == LC: continue
            if t == 'cyclonev_mac' and c['params'].get('output_clock', 'NONE').upper() == 'NONE': continue
            for q, ss in c['ports'].items():
                if q in OUTS.get(t, ()) or q in CLOCK_PORTS: continue
                if t == 'cyclonev_mlab_cell' and q == 'portbaddr': continue
                if t == 'dffeas': cls, ck = ('async' if q in ASYNC_PORTS[t] else 'sync'), self.ck(c, 'clk')
                elif t == 'cyclonev_ram_block':
                    cb = 'clk1' if c['params'].get('port_b_address_clock', 'clock1') == 'clock1' else 'clk0'
                    cls = 'async' if q in ASYNC_PORTS[t] else 'sync'
                    ck = self.ck(c, cb if q.startswith('portb') or q in ('ena1', 'ena3') else 'clk0') or self.ck(c, 'clk0')
                elif t == 'cyclonev_mlab_cell': cls, ck = ('async' if q in ASYNC_PORTS[t] else 'sync'), self.ck(c, 'clk0')
                elif t == 'cyclonev_mac': cls, ck = ('async' if q.startswith('aclr') else 'sync'), self.ck(c, 'clk')
                else: cls, ck = 'pad', None                       # I/O cells, PLL inputs: whatever reaches them acts at once
                for i, s in enumerate(ss): out[(n, q, i)] = (s, cls, ck)
        return out
class Eval:
    """three-valued evaluation of one netlist for capture cells of one signature; shares its BDD and variables"""
    def __init__(self, side, rules, sig, B, vid, common, nocut=frozenset(), bitorder=False, case=None, consts=None):
        """case: (force, known): registers held at one value, and relaxed launch points that are settled in this case.
        consts: the constant pass below for the same force"""
        self.S = side; self.N = side.N; self.R = rules; self.sig = sig; self.B = B; self.vid = vid
        self.force, self.known = case if case is not None else ({}, frozenset()); self.consts = consts
        self.common = common; self.nocut = nocut; self.m = {}; self.sm = {}; self.bitorder = bitorder
        self.other = None; self.lem = None; self.isrtl = False; self.want = set()
    def pair(self, other, lem):
        """self evaluates the RTL synthesis, other the netlist: nets of the same name with a logic cell behind them
        in both are compared on the way up (proven()), and a proven one is one three-valued variable in both"""
        self.other = other; other.other = self; self.lem = other.lem = lem; self.isrtl = True; other.isrtl = False
        other.want = self.want
    def proven(self, b):
        """is net b, in the netlist, known wherever it is after the RTL synthesis, with the same value? Then the
        logic above it may read one variable for both: the netlist's value is at least as known as that variable,
        and an evaluation with three values never gets less known when an input gets more known"""
        s = self.lem.get(b)
        if s is None:
            self.lem[b] = False                                   # a loop proves nothing
            o = self.other; B = self.B
            x = self.cell(self.N.drv[b][0])[self.N.drv[b][1]]; y = o.cell(o.N.drv[b][0])[o.N.drv[b][1]]
            r, z = (x, y) if self.isrtl else (y, x)
            f = B.OR(B.OR(B.AND(r[0], z[1]), B.AND(r[1], z[0])), B.AND(B.OR(r[0], r[1]), B.NOT(B.OR(z[0], z[1]))))
            s = self.lem[b] = f == 0
            if not s:
                # the untouched logic this comparison fails on: its variables may not take these values together
                # (a cell simplified where its inputs cannot be). main() opens it and evaluates the cell again
                self.want |= toopen(B, f, {v: n for n, v in self.vid.items()})
        return s
    def var(self, b):
        v = self.vid.get(b)
        if v is None: v = self.vid[b] = len(self.vid)
        x = self.B.var(v); return (x, self.B.NOT(x))
    def order(self, nets):
        """the variable order. Variables are made as the evaluation first meets them, depth first from the pin, which
        puts a selector above the data it selects (a wide read multiplexer stays small). With bitorder, the launch
        points behind these nets get their variables first, by bit index and then name (wide arithmetic stays
        small). main() tries the first and, for a cell that goes over the size limit, the second."""
        if not self.bitorder: return
        ls = set()
        for n in nets: ls |= self.S.cone(n)[1]
        def key(b):
            m = re.findall(r'\[(\d+)\]', b); return (int(m[-1]) if m else -1, b)
        for b in sorted(ls, key=key):
            if self.relaxed(b) and 'C:' + b not in self.vid: self.vid['C:' + b] = len(self.vid)
            if b not in self.vid: self.vid[b] = len(self.vid)
    def relaxed(self, b): return b not in self.known and self.R.unknown(self.S, b, self.sig)
    def settled(self, net):
        """no relaxed launch point behind this net"""
        b = self.N.res(net)[0]
        if b in CONST: return True
        r = self.sm.get(b)
        if r is None:
            self.sm[b] = True; d = self.N.drv.get(b)
            if d is not None:
                r = all(self.settled(x) for q, ss in self.N.cells[d[0]]['ports'].items() if q not in LOUT for x in ss)
            else:
                k = self.S.launch(b)
                r = not self.relaxed(b) and (k[0] not in ('mlab', 'dsp') or all(self.settled(x) for x in self.S.through(k)))
            self.sm[b] = r
        return r
    def lut(self, tt, ins):
        """known-1 and known-0 of a table over three-valued inputs (ins[0] is the table's lowest index bit)"""
        B = self.B
        if all(B.NOT(p) == n for p, n in ins):                    # every input known everywhere: ordinary evaluation
            t = list(tt)
            for p, n in ins: t = [t[i] if t[i] == t[i + 1] else B.ite(p, t[i + 1], t[i]) for i in range(0, len(t), 2)]
            return (t[0], B.NOT(t[0]))
        memo = {}
        def T(lo, hi, j):                                         # table slice [lo, hi) over inputs 0..j-1
            key = (lo, hi)
            if key in memo: return memo[key]
            seg = tt[lo:hi]
            if all(seg): r = (1, 0)
            elif not any(seg): r = (0, 1)
            else:
                mid = (lo + hi) // 2; l1, l0 = T(lo, mid, j - 1); h1, h0 = T(mid, hi, j - 1); p, n = ins[j - 1]
                r = (B.OR(B.OR(B.AND(p, h1), B.AND(n, l1)), B.AND(h1, l1)), B.OR(B.OR(B.AND(p, h0), B.AND(n, l0)), B.AND(h0, l0)))
            memo[key] = r; return r
        return T(0, len(tt), len(ins))
    def net(self, net):
        b, inv = self.N.res(net)
        if b in CONST: return (1, 0) if CONST[b] ^ inv else (0, 1)
        if b in self.force: return (1, 0) if self.force[b] ^ inv else (0, 1)
        if self.consts is not None:
            c = self.consts.net(b)
            if c != (0, 0): return (c[1], c[0]) if inv else c
        r = self.m.get(b)
        if r is None:
            self.m[b] = (0, 0)                                    # a loop reads as unknown
            d = self.N.drv.get(b)
            if d is not None:
                h = self.S.cone(b)[0]
                if h in self.common and h not in self.nocut:
                    # logic that is cell for cell the same in both netlists: one variable where it is settled, else
                    # one three-valued variable (unknown, or a value), the same in both netlists
                    if self.settled(b): r = self.var('H:' + h)
                    else:
                        u = self.var('U:' + h)[1]; v = self.var('V:' + h)[0]; r = (self.B.AND(u, v), self.B.AND(u, self.B.NOT(v)))
                elif self.lem is not None and 'P:' + b not in self.nocut and b in self.other.N.drv and self.proven(b):
                    u = self.var('U:P:' + b)[1]; v = self.var('V:P:' + b)[0]; r = (self.B.AND(u, v), self.B.AND(u, self.B.NOT(v)))
                else: r = self.cell(d[0])[d[1]]
            else:
                k = self.S.launch(b)
                if k[0] == 'zero': r = (0, 1)
                elif self.relaxed(b):
                    # settled or still changing: its own variable says which, so every mix of the two is a case
                    nc = self.var('C:' + b)[1]
                    if k[0] in ('mlab', 'dsp'):
                        for x in self.S.through(k):
                            p, n = self.net(x); nc = self.B.AND(nc, self.B.OR(p, n))
                    p, n = self.var(b); r = (self.B.AND(nc, p), self.B.AND(nc, n))
                elif k[0] in ('reg', 'free', 'async'): r = self.var(b)
                else:                                             # memory read or DSP block without registers
                    known = 1
                    for x in self.S.through(k):
                        p, n = self.net(x); known = self.B.AND(known, self.B.OR(p, n))
                    p, n = self.var(b); r = (self.B.AND(p, known), self.B.AND(n, known))
            self.m[b] = r
        return (r[1], r[0]) if inv else r
    def cell(self, name):
        r = self.m.get(('c', name))
        if r is not None: return r
        c = self.N.cells[name]; P = c['ports']; B = self.B; out = {}
        if 'combout' in P:
            ins, tt = local_tt(c); out['combout'] = self.lut(tt, [self.net(P[q][0]) for q in ins])
        if any(x in P for x in ('sumout', 'cout', 'shareout')):
            m = int(c['params']['lut_mask'], 16); sh = c['params'].get('shared_arith') == 'on'
            def lut4(mask16, ports):
                ins = [q for q in ports if q in P]; tt = []
                for a in range(1 << len(ins)):
                    v = {q: 1 for q in ports}
                    for i, q in enumerate(ins): v[q] = (a >> i) & 1
                    tt.append((mask16 >> sum(v[q] << i for i, q in enumerate(ports))) & 1)
                return self.lut(tt, [self.net(P[q][0]) for q in ins])
            f0 = lut4(m & 0xFFFF, ('dataa', 'datab', 'datac', 'datad')); f2 = lut4((m >> 32) & 0xFFFF, ('dataa', 'datab', 'datac', 'datad'))
            ci = self.net(P['cin'][0]) if 'cin' in P else (0, 1)
            if sh: a2 = self.net(P['sharein'][0]) if 'sharein' in P else (0, 1)
            else:
                x = lut4((m >> 32) & 0xFFFF, ('dataa', 'datab', 'datac', 'dataf')); a2 = (x[1], x[0])
            def xor(x, y): return (B.OR(B.AND(x[0], y[1]), B.AND(x[1], y[0])), B.OR(B.AND(x[0], y[0]), B.AND(x[1], y[1])))
            if 'sumout' in P: out['sumout'] = xor(f0, xor(a2, ci))
            if 'cout' in P:
                out['cout'] = (B.OR(B.AND(f0[0], a2[0]), B.OR(B.AND(f0[0], ci[0]), B.AND(a2[0], ci[0]))),
                               B.OR(B.AND(f0[1], a2[1]), B.OR(B.AND(f0[1], ci[1]), B.AND(a2[1], ci[1]))))
            if 'shareout' in P: out['shareout'] = f2
        self.m[('c', name)] = out; return out
class Consts(Eval):
    """what is constant whatever every launch point does, when the registers of force have their value: 1, 0 or unknown
    (no variables). Most cells behind a two-clock path end here: with the ARM7's phase at 0 every enable is 0"""
    def __init__(self, side, force):
        Eval.__init__(self, side, None, None, BDD(16), {}, set(), case=(force, frozenset()))
    def var(self, b): return (0, 0)
    def net(self, net):
        b, inv = self.N.res(net)
        if b in CONST: return (1, 0) if CONST[b] ^ inv else (0, 1)
        if b in self.force: return (1, 0) if self.force[b] ^ inv else (0, 1)
        r = self.m.get(b)
        if r is None:
            self.m[b] = (0, 0); d = self.N.drv.get(b)
            if d is not None: r = self.cell(d[0])[d[1]]
            else: r = (0, 1) if self.S.launch(b)[0] == 'zero' else (0, 0)
            self.m[b] = r
        return (r[1], r[0]) if inv else r
class After(Eval):
    """the clock after: the register r unknown, every other launch point known. Logic that does not read r is a free
    variable (that can only add states) unless nocut names it"""
    def __init__(self, side, r, B, vid, nocut, consts):
        Eval.__init__(self, side, self, None, B, vid, set(), nocut, case=(consts.force, frozenset()), consts=consts); self.r = r
    def unknown(self, S, b, sig): return b == self.r
    def net(self, net):
        b = self.N.res(net)[0]
        if b not in CONST and b in self.N.drv and b not in self.m:
            h, ls = self.S.cone(b)
            if self.r not in ls and h not in self.nocut and self.consts.net(b) == (0, 0): self.m[b] = self.var('H:' + h)
        return Eval.net(self, net)
def whole(e, S, cell, held=None):
    """known-1 and known-0 of a register's next value, ena ? (sclr ? 0 : sload ? asdata : d) : q. A pin that cannot
    matter (the enable is constantly 0, or the other data is always selected) is not evaluated. held: the value it
    keeps when that is not its known present one"""
    cc = S.N.cells[cell]['ports']; X = (0, 0)
    qb = S.N.res(cc['q'][0])[0]
    if held is not None: q = held
    elif S.launch(qb)[0] == 'zero': q = (0, 1)
    elif qb in e.force: q = (1, 0) if e.force[qb] else (0, 1)
    else: q = e.var(qb)
    en = e.net(cc['ena'][0]) if 'ena' in cc else (1, 0)
    if en == (0, 1): return q
    sc = e.net(cc['sclr'][0]) if 'sclr' in cc else (0, 1)
    sl = X if sc == (1, 0) else e.net(cc['sload'][0]) if 'sload' in cc else (0, 1)
    ad = (X if sl == (0, 1) or sc == (1, 0) else e.net(cc['asdata'][0])) if 'asdata' in cc else (0, 1)
    dd = (X if sl == (1, 0) or sc == (1, 0) else e.net(cc['d'][0])) if 'd' in cc else (0, 1)
    tt = []                                           # inputs: ena, sclr, sload, asdata, d, q
    for a in range(64):
        i = [(a >> j) & 1 for j in range(6)]
        tt.append((0 if i[1] else (i[3] if i[2] else i[4])) if i[0] else i[5])
    return e.lut(tt, [en, sc, sl, ad, dd, q])
def offnet(S, cell, port):
    """the write enable that guards this pin of a memory, or None"""
    c = S.N.cells[cell]; t = c['type']; P = c['ports']; we = None
    if t == 'cyclonev_mlab_cell': we = 'ena0' if port in ('portadatain', 'portaaddr', 'portabyteenamasks') else None
    elif t == 'cyclonev_ram_block':
        if port in ('portadatain', 'portabyteenamasks') or (port == 'portaaddr' and 'portadataout' not in P): we = 'portawe'
        elif port in ('portbdatain', 'portbbyteenamasks'): we = 'portbwe'
    return S.N.res(P[we][0]) if we is not None and we in P else None
def after(S, force):
    """the registers that hold a constant after a clock edge at which the registers of force have these values,
    whatever everything else is (settled or still changing): {output net: value}"""
    e = Consts(S, force); K = {}
    for n, c in S.N.cells.items():
        if c['type'] != 'dffeas': continue
        q = S.N.res(c['ports']['q'][0])[0]
        if S.launch(q)[1] is None or any(p in c['ports'] and S.N.res(c['ports'][p][0])[0] not in CONST for p in ASYNC_PORTS['dffeas']): continue
        w = whole(e, S, n)
        if w in ((1, 0), (0, 1)): K[q] = w[0]
    return K
def unread(S, pins, cell, ck, K, LIM):
    """is the value register cell takes at a clock edge never looked at, when the registers of K are constant after
    that edge? True when, with the register unknown afterwards, every register, memory and DSP pin that reads it at
    the next edge is known all the same (or guarded by a write enable known 0), and it is itself loaded again there:
    the ARM7's result register is loaded in the phase after which its flags' enables are 0. pins: S.pins()"""
    r = S.N.res(S.N.cells[cell]['ports']['q'][0])[0]; todo = {('reg', cell)}
    cz = Consts(S, {g: v for g, v in K.items() if S.launch(g)[1] == ck and g != r})
    for k, (s, cls, ckp) in pins.items():
        if r not in S.cone(s)[1]: continue
        if cls != 'sync' or ckp != ck: return False
        todo.add(('reg', k[0]) if S.N.cells[k[0]]['type'] == 'dffeas' else ('pin', S.N.res(s), offnet(S, k[0], k[1])))
    for u in sorted(todo, key=str):
        nocut = set()
        for it in range(40):
            B = BDD(LIM); vid = {}; e = After(S, r, B, vid, nocut, cz); off = 0
            try:
                if u[0] == 'reg': w = whole(e, S, u[1], (0, 0) if u[1] == cell else None)
                else:
                    w = e.net(u[1][0])
                    if u[2] is not None: o = e.net(u[2][0]); off = o[0] if u[2][1] else o[1]
                f = B.AND(B.NOT(B.OR(w[0], w[1])), B.NOT(off))
                if f == 0: break
                cut = toopen(B, f, {v: n for n, v in vid.items()})
            except (Over, MemoryError): return False
            B.free()
            if not cut: return False
            nocut |= cut
        else: return False
    return True
def support(B, f):
    seen = set(); st = [f]; vs = set()
    while st:
        x = st.pop()
        if x < 2 or x in seen: continue
        seen.add(x); v, lo, hi = B.n[x]; vs.add(v); st.append(lo); st.append(hi)
    return vs
def toopen(B, f, names):
    """the untouched logic to open next for a failing condition f: the variables that f needs at one value (a state
    that cannot occur mostly shows there), or, when there is none, all it names"""
    cut = [v for v in support(B, f) if names[v][:2] in ('H:', 'U:', 'V:')]
    need = {names[v][2:] for v in cut if B.AND(f, B.var(v)) == 0 or B.AND(f, B.NOT(B.var(v))) == 0}
    return need or {names[v][2:] for v in cut}
def witness(B, f, names):
    out = []; x = f
    while x >= 2:
        v, lo, hi = B.n[x]
        if hi != 0: out.append(names[v][-34:] + '=1'); x = hi
        else: out.append(names[v][-34:] + '=0'); x = lo
    return ', '.join(out[:8])
def short(n): return re.sub(r'(^|\|)[^|:]+:', r'\1', n)                 # hierarchy path without entity names
class Rules:
    """the constraints as the timing analyzer read them (EXC.txt) and which launch points they leave unknown"""
    def __init__(self, path, sides):
        self.clocks = {}; self.target = {}; cmds = {}; args = collections.defaultdict(list)
        for l in open(path, errors='replace'):
            f = l.rstrip('\n').split('\t')
            if f[0] == 'CLOCK':
                self.clocks[f[1]] = f[2]
                for t in f[3:]:
                    if t: self.target[t] = f[1]
            elif f[0] == 'CMD': cmds[int(f[1])] = (f[2], f[3].split() if len(f) > 3 else [])
            elif f[0] == 'ARG': args[int(f[1])].append((f[2], [x for x in f[3:] if x]))
        self.groups = []; self.exc = []
        for i in sorted(cmds):
            c, o = cmds[i]
            if c == 'set_clock_groups':
                gs = []
                for opt, vals in args[i]:
                    if opt != '-group': continue
                    g = set()
                    for v in vals:
                        t, n = v.split(':', 1)
                        g |= set(n.split()) if t == 'text' else {n}
                    gs.append(g)
                self.groups.append(gs); continue
            fr = to = None; empty = False
            for opt, vals in args[i]:
                side = 'from' if 'from' in opt else 'to' if opt.endswith('to') else None
                if side is None: empty = True; continue                    # -through: not used by these constraints; skip the line
                objs = set()
                for v in vals:
                    t, n = v.split(':', 1)
                    if t == 'text': objs |= {('clk' if x in self.clocks else 'reg', x) for x in n.split()}
                    else: objs.add(('clk' if t == 'clk' else 'port' if t == 'port' else 'reg', n))
                if not objs: empty = True
                if side == 'from': fr = objs
                else: to = objs
            if empty: continue                                             # an empty collection: the analyzer ignores the constraint
            kind = c[4:]; val = None
            nums = [x for x in o if re.match(r'^-?[0-9.]+$', x)]
            if nums: val = float(nums[-1])
            self.exc.append({'id': i, 'kind': kind, 'opts': o, 'val': val, 'from': fr, 'to': to,
                             'fnode': None if fr is None else {n for t, n in fr if t != 'clk'}, 'fclk': None if fr is None else {n for t, n in fr if t == 'clk'},
                             'tnode': None if to is None else {n for t, n in to if t != 'clk'}, 'tclk': None if to is None else {n for t, n in to if t == 'clk'}})
        # the clock nets of the netlists: a PLL counter's output, or an input pin
        self.netclk = {}
        for S in sides:
            for n, c in S.N.cells.items():
                if c['type'] == 'cyclonev_pll_output_counter' and 'divclk' in c['ports']:
                    t = short(n) + '|divclk'
                    if t in self.target: self.netclk[S.N.res(c['ports']['divclk'][0])[0]] = self.target[t]
        for t, name in self.target.items():
            self.netclk.setdefault(t, name); self.netclk.setdefault(t + '~input', name)
        self.tobase = collections.defaultdict(set); self.frbase = collections.defaultdict(set)
        for e in self.exc:
            for n in (e['tnode'] or ()):
                if '~' in n: self.tobase[n.split('~')[0]].add(e['id'])
            for n in (e['fnode'] or ()):
                if '~' in n: self.frbase[n.split('~')[0]].add(e['id'])
        self.byid = {e['id']: e for e in self.exc}; self.um = {}
    def sig(self, S, cell, clknet):
        """what decides the unknown launch points of a capture cell: its clock and the constraints naming it"""
        c = S.N.cells[cell]
        if c['type'] == 'dffeas':
            q = c['ports']['q'][0]; ids = frozenset(e['id'] for e in self.exc if e['tnode'] is not None and q in e['tnode'])
        else: ids = frozenset(self.tobase.get(base(cell), ()))
        return (clknet, ids)
    def unknown(self, S, b, sig):
        """is launch point b (a net no logic cell drives) unknown for capture cells of this signature?"""
        if sig is None: return False
        key = (b, sig)
        if key not in self.um: self.um[key] = self._unknown(S, b, S.launch(b), sig)
        return self.um[key]
    def _unknown(self, S, b, k, sig):
        if k[0] in ('zero', 'free', 'dsp'): return False
        if k[0] == 'async': return True
        ca = self.netclk.get(k[1]); cb = self.netclk.get(sig[0])
        if ca is None or cb is None: return k[1] != sig[0]                  # a clock the constraints do not know: only its own registers are timed
        if ca != cb:
            for gs in self.groups:
                ga = [i for i, g in enumerate(gs) if ca in g]; gb = [i for i, g in enumerate(gs) if cb in g]
                if ga and gb and ga != gb: return True
        e = S.drvany.get(b); cell = e[0] if e else None
        isreg = cell is not None and S.N.cells[cell]['type'] == 'dffeas'
        fb = self.frbase.get(base(cell), ()) if cell is not None and not isreg else ()
        best = {}
        for x in self.exc:
            if x['from'] is None: fm = 1
            elif (b in x['fnode']) if isreg else (x['id'] in fb): fm = 2
            elif ca in x['fclk']: fm = 1
            else: continue
            if x['to'] is None: tm = 1
            elif x['id'] in sig[1]: tm = 2
            elif cb in x['tclk']: tm = 1
            else: continue
            if x['kind'] != 'multicycle_path': return True                 # false path, max or min delay: not held to one clock
            what = 'hold' if '-hold' in x['opts'] else 'setup'
            sc = (fm, tm)
            if what not in best or sc > best[what][0]: best[what] = (sc, x['val'])
        # a multicycle path leaves a capture edge inside the window in which the data may arrive only when the hold
        # check is moved too (-setup 2 -hold 1: anywhere in two clocks). -setup N alone keeps the window at one
        # clock (the hold check follows the setup check): every capture edge still gets settled data
        return 'hold' in best and best['hold'][1] is not None and best['hold'][1] >= 1
_WORK = None
def _call(job): return _WORK(job)
def small():
    """a worker's memory has an end, NETOPT_WORKER_MB (3000) over what it starts with: a proof that needs more counts as over the size limit. Without one
    four workers of firstedge.py took 18 GB and brought down everything else on the machine, a fit among it (2026-12-24)"""
    import resource; cap = int(open('/proc/self/statm').read().split()[0]) * resource.getpagesize() + int(os.environ.get('NETOPT_WORKER_MB', '3000')) * 2 ** 20
    resource.setrlimit(resource.RLIMIT_AS, (cap, cap))
def main(argv):
    rtlp, netp, excp, outp = argv[1:5]; t0 = time.time()
    def load(i): return pickle.load(open(argv[i], 'rb')) if len(argv) > i and argv[i] not in ('', '-') else None
    zeros = readzeros(argv[5] if len(argv) > 5 else None); pairs = load(6) or []; settle = load(7) or {}
    LIM = int(os.environ.get('NETOPT_XROB_LIMIT', '400000')); ONLY = os.environ.get('NETOPT_XROB_ONLY'); TRACE = os.environ.get('NETOPT_XROB_TRACE'); SHOW = os.environ.get('NETOPT_XROB_SHOW')
    R = Side(rtlp, zeros); Z = Side(netp, zeros); RU = Rules(excp, (R, Z)); pr = R.pins(); pz = Z.pins()
    pmap = collections.defaultdict(set)
    for a, b in pairs: pmap[a].add(b); pmap[b].add(a)
    fail = []; stat = collections.Counter(); hasunk = {}
    def anyunk(S, net, sig):
        b = S.N.res(net)[0]
        if b in CONST: return False
        key = (id(S), b, sig); r = hasunk.get(key)
        if r is None:
            hasunk[key] = False; d = S.N.drv.get(b)
            if d is not None: r = any(anyunk(S, x, sig) for q, ss in S.N.cells[d[0]]['ports'].items() if q not in LOUT for x in ss)
            else:
                k = S.launch(b); r = RU.unknown(S, b, sig) or (k[0] in ('mlab', 'dsp') and any(anyunk(S, x, sig) for x in S.through(k)))
            hasunk[key] = r
        return r

    # ---- the units to evaluate: a register as a whole, or a pair of nets that one or more memory and DSP pins read
    units = {}
    def inboth(cell): return all(cell in S.N.cells and S.N.cells[cell]['type'] == 'dffeas' for S in (R, Z))
    def control(S, k, s, ck):
        """a control or load input that only one of the netlists gives a register both have (ctl.py): the register as a whole"""
        sig = RU.sig(S, k[0], ck); stat['register inputs only one of the netlists uses'] += 1
        if not anyunk(S, s, sig): stat['  of them timed in one clock'] += 1; return
        units.setdefault((sig, k[0]), []).append(k); stat['  evaluated'] += 1
    for k, (s, cls, ck) in pz.items():
        if ONLY and k[0] != ONLY: continue
        if k not in pr:
            if cls != 'sync' or not inboth(k[0]): stat['pins only in the netlist'] += 1; fail.append((k, 'a capture pin the RTL synthesis does not have'))
            else: control(Z, k, s, ck)
            continue
        hz, lz = Z.cone(s); hr, lr = R.cone(pr[k][0])
        if cls != 'sync':
            direct = Z.N.res(s)[0] not in Z.N.drv and R.N.res(pr[k][0])[0] not in R.N.drv
            stat['asynchronous inputs and pins behind logic' if not direct else 'asynchronous inputs and pins without logic'] += 1
            if hz != hr: stat['  of them with another logic cone'] += 1; fail.append((k, 'logic of an asynchronous input or a pin differs'))
            continue
        sig = RU.sig(Z, k[0], ck)
        if not anyunk(Z, s, sig) and not anyunk(R, pr[k][0], sig): stat['pins timed in one clock'] += 1; continue
        stat['pins behind a relaxed path, another clock or an input'] += 1
        if hz == hr: stat['  of them with the same logic cone'] += 1; continue
        key = (sig, k[0]) if Z.N.cells[k[0]]['type'] == 'dffeas' else (sig, R.N.res(pr[k][0]), Z.N.res(s), offnet(Z, k[0], k[1]))
        units.setdefault(key, []).append(k); stat['  evaluated'] += 1
    for k, (s, cls, ck) in pr.items():
        if k in pz or (ONLY and k[0] != ONLY): continue
        if not inboth(k[0]): stat['pins only in the RTL synthesis (registers the netlist no longer has)'] += 1
        elif cls != 'sync': fail.append((k, 'an asynchronous input the netlist no longer has'))
        else: control(R, k, s, ck)
    common = {h for h, l in R.hm.values()} & {h for h, l in Z.hm.values()}

    # ---- the cases of a unit. With witnesses (SETTLE.pkl) for all its relaxed launch points of its own clock: the
    # states with every witness off, all launch points free; and, where it reads other relaxed ones, any state with
    # those settled. Without: any state, all launch points free
    def nets(key):
        """(netlist, net) for every net the unit's value depends on"""
        if len(key) == 4: return [(R, key[1][0]), (Z, key[2][0])] + ([(Z, key[3][0])] if key[3] else [])
        out = []
        for S in (R, Z):
            for q, ss in S.N.cells[key[1]]['ports'].items():
                if q not in CLOCK_PORTS and q not in ASYNC_PORTS['dffeas'] and q not in OUTS['dffeas']: out += [(S, x) for x in ss]
        return out
    settledby = {}                                     # witnesses -> the launch registers each of them settles
    def cases(key):
        sig = key[0]; U = {}
        for S, n in nets(key):
            for b in S.cone(n)[1]:
                if b not in U and RU.unknown(S, b, sig): U[b] = S
        own = [b for b, S in U.items() if settle.get(b) and S.launch(b)[1] == sig[0]]
        F = frozenset.intersection(*[frozenset(settle[b]) for b in own]) if own else frozenset()
        F = frozenset((g, v) for g, v in F if R.launch(g) == ('reg', sig[0], None) and not RU.unknown(R, g, sig))
        if not F: return [(frozenset(), False)]
        if F not in settledby: settledby[F] = frozenset(b for b, w in settle.items() if F <= frozenset(w))
        return [(F, True)] + ([(F, False)] if len(own) < len(U) else [])
    cmemo = {}
    def consts(S, force):
        k = (id(S), tuple(sorted(force.items())))
        if k not in cmemo: cmemo[k] = Consts(S, force)
        return cmemo[k]
    def evals(sig, case, B, vid, nocut=frozenset(), bitorder=False, more=()):
        F, off = case; force = {g: 1 - v for g, v in F} if off else {}; known = settledby[F] if F and not off else frozenset()
        force.update(more)
        return [Eval(S, RU, sig, B, vid, common, nocut, bitorder, (force, known), consts(S, force)) for S in (R, Z)]
    def check(key, B, vid, er, ez):
        """None when the unit passes, else (reason, failing condition)"""
        def care(f):
            if not pmap or f == 0: return f
            names = {v: n for n, v in vid.items()}; sup = {names[v] for v in support(B, f)}
            for a in sup:
                for b in pmap.get(a, ()):
                    if a < b and b in sup:
                        f = B.AND(f, B.NOT(B.AND(B.var(vid[a]), B.var(vid[b]))))
                        if f == 0: return 0
            return f
        for S, n in nets(key): (er if S is R else ez).order([n])
        if len(key) == 4:
            # a pin of a memory or DSP block: the same function in both netlists (seqeq.py), so pin by pin. A write
            # port's data, byte enables and address do not matter where its write enable is known 0
            off = 0
            if key[3] is not None:
                p = ez.net(key[3][0]); off = p[0] if key[3][1] else p[1]
                if off == 1: return None
            def at(e, x): p = e.net(x[0]); return (p[1], p[0]) if x[1] else p
            w1, w0 = at(er, key[1]); x1, x0 = at(ez, key[2]); why = 'unknown where the RTL synthesis has a known value'
        else:
            # a register: the netlists agree on its next value, ena ? (sclr ? 0 : sload ? asdata : d) : q, not on each input
            # (seqeq.py). It must keep or take a known value wherever it does after the RTL synthesis
            off = 0; w1, w0 = whole(er, R, key[1]); x1, x0 = whole(ez, Z, key[1])
            why = 'the register can take an unknown value where it cannot after the RTL synthesis'
        g = care(B.OR(B.AND(w1, x0), B.AND(w0, x1)))
        if g != 0: return ('not the same value', g)
        f = care(B.AND(B.AND(B.OR(w1, w0), B.NOT(B.OR(x1, x0))), B.NOT(off)))
        return None if f == 0 else (why, f)
    def gate(key, case):
        """the register values the unit's enable (a memory pin: its write enable) needs before it can be anything but
        known 0 in one of the netlists: in every other state the unit holds and there is nothing to check. {} when it
        has no enable, None when it is known 0 in every state. A reset in the enable of a register that the phase
        gates leaves only the states with the reset on, and there the data is a constant"""
        if len(key) == 4: pin = lambda S: None if key[3] is None else key[3] if S is Z else (0, 0)
        else: pin = lambda S: S.N.res(S.N.cells[key[1]]['ports']['ena'][0]) if 'ena' in S.N.cells[key[1]]['ports'] else None
        if pin(Z) is None or pin(R) is None: return {}
        more = {}; nocut = set()
        for it in range(60):
            B = BDD(LIM // 4); vid = {}; er, ez = evals(key[0], case, B, vid, nocut, False, more); E = 0
            try:
                for S, e in ((R, er), (Z, ez)):
                    x = pin(S)
                    if x == (0, 0): continue
                    r = e.net(x[0]); E = B.OR(E, B.NOT(r[0] if x[1] else r[1]))
                if E == 0: B.free(); return None
                names = {v: n for n, v in vid.items()}; new = {}; cut = set()
                for v in support(B, E):
                    one = B.AND(E, B.NOT(B.var(v))) == 0
                    if not one and B.AND(E, B.var(v)) != 0: continue
                    if names[v][:2] in ('H:', 'U:', 'V:'): cut.add(names[v][2:])
                    elif names[v][:2] != 'C:' and (R if names[v] in R.drvany else Z).launch(names[v])[0] == 'reg': new[names[v]] = 1 if one else 0
            except Over: B.free(); return more
            B.free()
            if not new and not (cut - nocut): return more
            more.update(new); nocut |= cut
        return more
    amemo = {}
    def notread(key, case, more):
        force = {g: 1 - v for g, v in case[0]}; force.update(more); k = tuple(sorted(force.items()))
        if k not in amemo: amemo[k] = after(Z, force)
        return unread(Z, pz, key[1], key[0][0], amemo[k], LIM // 4)
    def bysat(key, case, more):
        """the unit over the launch points alone, as and-inverter networks: True when ABC proves that no state fails, False
        when it has one, None when it does not decide"""
        F, off = case; force = {g: 1 - v for g, v in F} if off else {}; known = settledby[F] if F and not off else frozenset()
        force.update(more); A = AIG(); vid = {}
        er, ez = [Eval(S, RU, key[0], A, vid, frozenset(), frozenset(), False, (force, known), consts(S, force)) for S in (R, Z)]
        off = 0
        if len(key) == 4:
            if key[3] is not None: p = ez.net(key[3][0]); off = p[0] if key[3][1] else p[1]
            def at(e, x): p = e.net(x[0]); return (p[1], p[0]) if x[1] else p
            (w1, w0), (x1, x0) = at(er, key[1]), at(ez, key[2])
        else: (w1, w0), (x1, x0) = whole(er, R, key[1]), whole(ez, Z, key[1])
        f = A.OR(A.OR(A.AND(w1, x0), A.AND(w0, x1)), A.AND(A.AND(A.OR(w1, w0), A.NOT(A.OR(x1, x0))), A.NOT(off)))
        for a in pmap:
            for b in pmap[a]:
                if a < b and a in vid and b in vid: f = A.AND(f, A.NOT(A.AND(A.var(vid[a]), A.var(vid[b]))))
        return True if f == 0 else cec(A, f, 0, 120)
    def alone(job):
        """one unit in one case by itself, opening the untouched logic the failing condition names: (key, failure or None, rounds, text)"""
        key, case = job; why = None; lines = []; n = 0; cell = units[key][0][0]; more = gate(key, case)
        if more is None: return key, None, 1, lines
        # the next way only where the one before goes over the size limit: ABC, then the other variable order, then both
        # again with the nets of the same name compared on the way up (Eval.pair), then all four with ten times the size
        ways = 0
        for lim, bitorder, lemmas in [(k, b, l) for k in (LIM, 10 * LIM) for l in (False, True) for b in (False, True)]:
            nocut = set(); why = None; over = False
            for it in range(200):
                er = None; n += 1
                try:
                    B = BDD(lim); vid = {}; er, ez = evals(key[0], case, B, vid, nocut, bitorder, more)
                    if lemmas: er.pair(ez, {})
                    r = check(key, B, vid, er, ez)
                    if r is None: why = None; break
                    names = {v: n for n, v in vid.items()}; cut = toopen(B, r[1], names)
                    if cut and er.want - nocut: cut = er.want - nocut      # first what the comparisons on the way up failed on
                    if not cut:
                        why = r[0] + ': ' + witness(B, r[1], names)
                        if SHOW and SHOW in cell:
                            asg = {}; x = r[1]
                            while x >= 2:
                                v, lo, hi = B.n[x]
                                if hi != 0: asg[v] = 1; x = hi
                                else: asg[v] = 0; x = lo
                            def at(f):
                                while f >= 2:
                                    v, lo, hi = B.n[f]; f = hi if asg.get(v, 0) else lo
                                return f
                            for nm, e, S in (('RTL', er, R), ('NET', ez, Z)):
                                cc = S.N.cells[cell]['ports']; row = []
                                for q in sorted(cc):
                                    if q in CLOCK_PORTS or q in OUTS.get(S.N.cells[cell]['type'], ()): continue
                                    vals = ''
                                    for x in cc[q]:
                                        p1, p0 = e.net(x); vals += '1' if at(p1) else '0' if at(p0) else 'X'
                                    row.append('%s=%s' % (q, vals))
                                lines.append('      %s %s' % (nm, ' '.join(row)))
                            lines.append('      state%s%s: ' % (' (%s)' % ', '.join('%s not %d' % (short(g), v) for g, v in sorted(case[0])) if case[1] else '',
                                                                ''.join(' %s=%d' % (short(g)[-40:], v) for g, v in sorted(more.items())))
                                         + ', '.join('%s=%d' % (names[v][-60:], asg[v]) for v in sorted(asg))[:1500])
                        break
                    nocut |= cut; B.free()
                except (Over, MemoryError) as x:
                    if isinstance(x, Over) and er is not None and er.want - nocut: nocut |= er.want; B.free(); continue
                    why = 'not decided: over the limit of %d nodes' % lim; over = True; break
            else: why = 'not decided: 200 rounds'; over = True
            B.free()
            if why is not None and case[1] and len(key) == 2 and not bitorder and not lemmas and notread(key, case, more):
                return key, None, n, ['      (its value after such an edge is not read)'] if TRACE else []
            if not over: break
            ways += 1
            if ways == 1:
                r = bysat(key, case, more); n += 1
                if r is not None:
                    why = None if r else 'unknown where the RTL synthesis has a known value: a state found by the SAT solver'
                    if r or not (case[1] and len(key) == 2 and notread(key, case, more)): return key, why, n, ['      (decided by ABC)'] if TRACE else []
                    return key, None, n, []
        return key, why, n, lines

    groups = collections.defaultdict(list)
    for key in units:
        for case in cases(key): groups[(key[0], case)].append(key)
    print('xrob: %d capture pins, %d to evaluate as %d units in %d groups, %d constraints, %d clocks, %d launch registers with a witness, %.0fs' % (
        len(pz), stat['  evaluated'], len(units), len(groups), len(RU.exc), len(RU.clocks), sum(1 for w in settle.values() if w), time.time() - t0), flush=True)
    jobs = []
    for (sig, case), keys in sorted(groups.items(), key=lambda kv: (-len(kv[1]), str(kv[0][0][0]), sorted(kv[0][0][1]), sorted(kv[0][1][0]), kv[0][1][1])):
        B = BDD(LIM); vid = {}; er, ez = evals(sig, case, B, vid); n = 0
        for key in sorted(keys, key=str):
            try: ok = check(key, B, vid, er, ez) is None
            except Over: ok = False; B.free(); B = BDD(LIM); vid = {}; er, ez = evals(sig, case, B, vid)
            if not ok: jobs.append((key, case)); n += 1
        B.free()
        print('  group %s (%s)%s%s: %d pins in %d units, %d units left, %.0fs' % (
            str(sig[0])[-16:], (RU.netclk.get(sig[0]) or '?')[-28:], ''.join(' +%d' % i for i in sorted(sig[1])),
            '' if not case[0] else ', %d witnesses off' % len(case[0]) if case[1] else ', its own clock settled',
            sum(len(units[k]) for k in keys), len(keys), n, time.time() - t0), flush=True)
    global _WORK
    _WORK = alone; NW = int(os.environ.get('NETOPT_WORKERS', '4')); pool = None
    if NW > 1 and len(jobs) > 1:
        import multiprocessing
        pool = multiprocessing.get_context('fork').Pool(NW, small)      # the workers get the netlists and the constants as they are now
    bad = {}
    for key, why, rounds, lines in (pool.imap(_call, jobs, 1) if pool else map(alone, jobs)):
        if why is not None and key not in bad: bad[key] = why
        if TRACE: print('    %s %s: %s after %d rounds, %.0fs' % (units[key][0][0][-60:], units[key][0][1], 'passes' if why is None else why[:60], rounds, time.time() - t0), flush=True)
        for l in lines: print(l)
    if pool: pool.close(); pool.join()
    for key in units:
        if key in bad: fail += [(k, bad[key]) for k in units[key]]
    stat['  of them evaluated again with opened logic'] = sum(len(units[k]) for k in {j[0] for j in jobs})
    und = sum(1 for k, why in fail if why.startswith('not decided'))
    for k, v in sorted(stat.items(), key=lambda kv: kv[0].strip()): print('  %-72s %d' % (k, v))
    kinds = collections.Counter(why.split(':')[0] for _, why in fail)
    for k, why in fail[:40]: print('  FAILS: %s %s[%d]: %s' % (k[0][-70:], k[1], k[2], why[:230]))
    with open(outp, 'w') as fh:
        for k, why in fail: fh.write('%s\t%s\t%d\t%s\n' % (k[0], k[1], k[2], why.split(':')[0]))
    print('xrob: %d pins fail (%s); %d of them not decided; %.0fs  RESULT %s' % (len(fail), ', '.join('%d %s' % (v, k) for k, v in kinds.most_common()) or 'none', und, time.time() - t0, 'PASS' if not fail else 'FAIL'))
    return 1 if fail else 0
if __name__ == '__main__':
    if len(sys.argv) < 5: sys.exit(__doc__)
    sys.exit(main(sys.argv))
