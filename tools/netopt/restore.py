#!/usr/bin/env python3
"""restore.py RTL.pkl NET.pkl NET.vqm FAIL.txt OUT.vqm [ZEROS] [GATED.txt] [EXC.txt]: the capture pins xrob.py lists get the
logic of the RTL synthesis back.

First, where that is enough, a gate alone (GATED.txt: the pins that had their turn). Most pins fail because a net g
that held the pin at one value whatever the rest did (a write strobe, a phase) no longer does so by itself: the
simplification may write a cell's table freely where a state cannot occur, and with other inputs unknown the output
then is too. gates() finds those nets in the RTL synthesis's cone: with g at c and everything else unknown the pin is
v there and unknown in the netlist. The pin's driver then gives v whenever g is c, in its own table where it reads g
or has an input free (in a copy of the driver if anything else reads it: the gate is right for this pin only), else in one
new cell. g is only taken where it is the same function in both netlists (the same
structure, or proven by ABC). A memory's write enable goes first and alone: its address, data and byte enables may be
unknown while it is 0. A pin that still fails in the next round gets the whole cone back:

For each listed pin the netlist's driver is replaced by the cone the RTL synthesis built for that pin: its cells are
copied one for one (same table, same inputs in the same places) down to nets the netlist still has cell for cell as
the RTL synthesis built them (the same structure hash down to the launch points), to registers, memories, DSP
blocks and pins (the same in both netlists), or to a register the route removed as proven 0 (ZEROS), which
becomes the constant; a copied cell that then reads a constant, or one net twice, is written as the table over the
nets that are left. With EXC.txt (the constraints, as xrob.py reads them) a copy also stops at a net of the same name that is as
good: known, with the same value, wherever the RTL synthesis's is (Good). The passes that map windows again leave hardly a net as built, but most
of them are as good. A cell whose pins still fail after such a repair gets its cone down to the nets as built (a line `cut` in GATED.txt). Copies are shared between the pins. What the pin read before is removed where nothing else
reads it.
A register is restored as a whole (d, asdata, sload, sclr, ena): the proofs compare a register's next value, not
each pin, so its pins belong together. A memory's or DSP block's pin is restored alone (each is proven the same
function). A memory or DSP block that the cone passes through without a clock (an MLAB's read address, a DSP block
without output registers) has those inputs restored too.
Only plain logic cells are copied. An arithmetic cell (a cell of a carry chain) of the cone that the netlist no
longer has as built is not copied: the netlist's cell of that name gets its inputs restored in place, so the chain
stays one chain and every reader of it reads the RTL synthesis's logic again. Where the netlist has no such cell any more
(a chain the passes made shorter), the RTL synthesis's chain is copied up to the bit that is read, as a chain of its own; only a bit
at most SHORT cells from the chain's start is built as plain logic, one or two tables per bit. (Plain logic for every bit, as it was until
NDSPlay082, gave the divider a path of 67 tables: #4505 missed by 22.8 ns.) Cells restored in place change the logic behind other
pins too, so xrob.py runs again on the result and run.sh repeats the step while pins fail.
Nothing here is trusted: seqeq.py or wholeeq.py proves the result against the netlist before, and xrob.py checks it again."""
import sys, os, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.setrecursionlimit(1000000)
from nl import DIN, LOUT, LC, CONST, OUTS, BDD, local_tt, emit, cell_fn
from xrob import Side, Rules, Eval, Consts, readzeros, ASYNC_PORTS, CLOCK_PORTS
from aigcec import AIG, cec
from vqm import CELL
from nl import em
SHORT = 3
CONTROLS = {'ena', 'sclr', 'sload', 'asdata'}

class Cone:
    """the logic behind one net, evaluated with three values"""
    def __init__(self, S, b0):
        self.S = S; self.order = []; seen = set(); st = [(b0, 0)]; self.leaves = set(); self.consts = {}
        while st:
            b, up = st.pop()
            if up: self.order.append(self.cell(b)); continue
            if b in seen: continue
            seen.add(b)
            if b in CONST: self.consts[b] = CONST[b]; continue
            d = S.N.drv.get(b)
            if d is None:
                self.leaves.add(b)
                if S.launch(b)[0] == 'zero': self.consts[b] = 0
                continue
            st.append((b, 1))
            for p, ss in S.N.cells[d[0]]['ports'].items():
                if p not in LOUT: st.extend((S.N.res(x)[0], 0) for x in ss)
        self.nets = [o[0] for o in self.order] + sorted(self.leaves)
    def cell(self, b):
        n = self.S.N.drv[b][0]; c = self.S.N.cells[n]; res = self.S.N.res
        if not self.S.N.pure(n): return b, None, None                # a carry chain's cell: unknown here
        ins, tt = local_tt(c); return b, [res(c['ports'][p][0]) for p in ins], tt
    def value(self, b0, g, c):
        """net b0 with net g at c and everything else unknown: 0, 1 or None"""
        val = dict(self.consts); val[g] = c
        for b, src, tt in self.order:
            if b == g or tt is None: continue
            k = [(i, val[x] ^ inv) for i, (x, inv) in enumerate(src) if val.get(x) is not None]
            if not k and any(tt) and not all(tt): continue
            m = sum(1 << i for i, v in k); w = sum(v << i for i, v in k)
            r = set(tt[a] for a in range(len(tt)) if a & m == w)
            if len(r) == 1: val[b] = r.pop()
        return val.get(b0)

def gates(R, Z, todo, path, st, die, newcell, mask):
    """a gate where one is enough; what is left for this round (cell -> pins) goes back"""
    RN = R.N; ZN = Z.N; had = set(tuple(l.rstrip('\n').split('\t')) for l in open(path)) if os.path.exists(path) else set()
    out = collections.OrderedDict(); done = {}; log = []
    def aig(S, A, V, fn, b0):
        stk = [b0]
        while stk:
            b = stk[-1]
            if b in fn: stk.pop(); continue
            if b in CONST: fn[b] = CONST[b]; stk.pop(); continue
            d = S.N.drv.get(b)
            if d is None: fn[b] = 0 if S.launch(b)[0] == 'zero' else A.var(b); stk.pop(); continue
            c = S.N.cells[d[0]]; need = [x for p, ss in c['ports'].items() if p not in LOUT for x in [S.N.res(ss[0])[0]] if x not in fn]
            if need: stk.extend(need); continue
            def I(p):
                if p not in c['ports']: return None
                x, inv = S.N.res(c['ports'][p][0]); return fn[x] ^ 1 if inv else fn[x]
            for o, f in cell_fn(A, c, I).items(): fn[c['ports'][o][0]] = f
            stk.pop()
        return fn[b0]
    A = AIG(); FR = {}; FZ = {}; same = {}
    def equal(g):
        """is net g the same function in both netlists?"""
        if g not in same:
            if g in R.drvany or g in Z.drvany: same[g] = g in R.drvany and g in Z.drvany
            elif g not in RN.drv or g not in ZN.drv: same[g] = g not in RN.drv and g not in ZN.drv
            else: same[g] = R.cone(g)[0] == Z.cone(g)[0] or cec(A, aig(R, A, None, FR, g), aig(Z, A, None, FZ, g), 10) is True
        return same[g]
    def gate(cell, port, i):
        """True: the pin has its gates now"""
        (rb, ri), (zb, zi) = RN.res(RN.cells[cell]['ports'][port][i]), ZN.res(ZN.cells[cell]['ports'][port][i])
        if (rb, ri, zb, zi) in done: return done[(rb, ri, zb, zi)]
        done[(rb, ri, zb, zi)] = False
        if rb not in RN.drv or zb not in ZN.drv: return False
        CR = Cone(R, rb); CZ = Cone(Z, zb)
        if len(CR.order) > 600: return False
        inz = set(CZ.nets); need = []
        for g in reversed(CR.nets[:len(CR.order)]):                  # the nets nearest the pin first
            if g == rb: continue
            for c in (0, 1):
                v = CR.value(rb, g, c)
                if v is None or any(CR.value(g2, g, c) == c2 for g2, c2, v2 in need): continue      # a net above it does it already
                if not (g in ZN.drv or g in Z.drvany) or (CZ.value(zb, g, c) if g in inz else None) == v ^ ri ^ zi or not equal(g): continue
                need.append((g, c, v))
        for g in sorted(CR.leaves):
            for c in (0, 1):
                v = CR.value(rb, g, c)
                if v is None or g not in Z.drvany or any(CR.value(g2, g, c) == c2 for g2, c2, v2 in need): continue
                if (CZ.value(zb, g, c) if g in inz else None) != v ^ ri ^ zi: need.append((g, c, v))
        if not need: return False
        for g, c, v in need:
            if g in ZN.drv and zb in Cone(Z, g).nets: return False     # (g reads the pin's net: no gate from it)
        d = ZN.drv[zb]; C = ZN.cells[d[0]]; vz = lambda v: v ^ ri ^ zi
        if d[1] == 'combout' and ZN.pure(d[0]) and C['params'].get('extended_lut') != 'on':
            ins, tt = local_tt(C); src = [ZN.res(C['ports'][p][0]) for p in ins]; new = [g for g, c, v in need if g not in [b for b, inv in src]]
            if len(src) + len(set(new)) <= 6:
                nets = [b for b, inv in src] + sorted(set(new)); t = []
                for a in range(1 << len(nets)):
                    val = {b: (a >> k) & 1 for k, b in enumerate(nets)}
                    x = tt[sum((val[b] ^ inv) << k for k, (b, inv) in enumerate(src))]
                    for g, c, v in need:
                        if val[g] == c: x = vz(v)
                    t.append(x)
                if ZN.rd.get(zb, set()) - {(cell, port, i)} or zb in ZN.asink:      # something else reads the driver too, and the gate is not for that: a copy of it
                    nn = newcell(d[0], [(p, (b, False)) for p, b in zip(DIN, nets)], {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': mask(t, len(nets))})
                    st['cells copied from the RTL synthesis'] -= 1; st['new cells for a gate'] += 1
                    done[(rb, ri, zb, zi)] = (nn, zi); log.append((cell, port, [(g, c) for g, c, v in need])); return done[(rb, ri, zb, zi)]
                for p in list(ins): ZN.delin(d[0], p)
                for p, b in zip(DIN, nets): C['ports'][p] = [ZN.netname(b, False)]; ZN.rd[b].add((d[0], p, 0))
                C['params'] = dict(C['params'], lut_mask=mask(t, len(nets))); st['drivers that take the gate into their table'] += 1
                done[(rb, ri, zb, zi)] = True; log.append((cell, port, [(g, c) for g, c, v in need])); return True
        nets = [zb] + sorted(set(g for g, c, v in need))
        if len(nets) > 6: return False
        t = []
        for a in range(1 << len(nets)):
            val = {b: (a >> k) & 1 for k, b in enumerate(nets)}; x = val[zb]
            for g, c, v in need:
                if val[g] == c: x = vz(v)
            t.append(x)
        nn = newcell(d[0], [(p, (b, False)) for p, b in zip(DIN, nets)], {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': mask(t, len(nets))})
        st['cells copied from the RTL synthesis'] -= 1; st['new cells for a gate'] += 1
        done[(rb, ri, zb, zi)] = (nn, zi); log.append((cell, port, [(g, c) for g, c, v in need])); return done[(rb, ri, zb, zi)]
    for cell, pl in todo.items():
        rc, zc = RN.cells.get(cell), ZN.cells.get(cell)
        if rc is None or zc is None or rc['type'] != zc['type'] or {p: len(v) for p, v in rc['ports'].items()} != {p: len(v) for p, v in zc['ports'].items()}: out[cell] = pl; continue
        we = [x for x in pl if x[0] in ('portawe', 'portbwe')]
        if rc['type'] == 'dffeas': tries = [(p, 0) for p in ('ena', 'sclr', 'sload', 'asdata', 'd') if p in rc['ports']]
        else: tries = we or pl
        if any((cell, p, str(i)) in had for p, i in tries): out[cell] = pl; continue
        got = [x for x in tries if gate(cell, *x)]
        for x in got:
            r = gate(cell, *x)
            if r is not True: ZN.setin(cell, x[0], x[1], r[0], r[1])
        if not got or (rc['type'] != 'dffeas' and len(got) < len(tries)): out[cell] = [x for x in pl if x not in got]
        for x in tries: had.add((cell, x[0], str(x[1])))
        st['pins behind a gate'] += len(got)
    with open(path, 'w') as o:
        for x in sorted(had): o.write('\t'.join(x) + '\n')
    for cell, port, g in log: print('gate: %s %s: %s' % (cell[-90:], port, ', '.join('%s at %d' % (n[-60:], c) for n, c in g)))
    return out

class Good:
    """which nets of the netlist can stand for the RTL synthesis's net of the same name: known, with the same value, wherever that one is, for every mix of
    settled and changing launch points of the pins asked for (xrob.py's three values, any state, no witness; ABC decides). A copy of the RTL synthesis's cells
    on top of such nets is at least as known as its own cone, since a cell never gets less known when an input gets more known"""
    def __init__(self, R, Z, RU, pins, seconds=20):
        self.R = R; self.Z = Z; self.memo = {}; self.sec = seconds; self.need = collections.defaultdict(set); self.ev = {}; self.asked = 0
        pz = Z.pins()
        for cell, port, i in pins:
            if (cell, port, i) not in pz: continue
            sig = RU.sig(Z, cell, pz[(cell, port, i)][2])
            if sig not in self.ev: A = AIG(); vid = {}; self.ev[sig] = (A, [Eval(S, RU, sig, A, vid, frozenset(), consts=Consts(S, {})) for S in (R, Z)])
            st = [R.N.res(x)[0] for p, ss in R.N.cells[cell]['ports'].items() if p == port or R.N.cells[cell]['type'] == 'dffeas' and p not in OUTS['dffeas'] + CLOCK_PORTS for x in ss]
            while st:
                b = st.pop()
                if b in CONST or sig in self.need[b]: continue
                self.need[b].add(sig); d = R.N.drv.get(b); k = R.launch(b) if d is None else None
                if d is not None: st.extend(R.N.res(x)[0] for p, ss in R.N.cells[d[0]]['ports'].items() if p not in LOUT for x in ss)
                elif k[0] in ('mlab', 'dsp'): st.extend(R.N.res(x)[0] for x in R.through(k))
    def __call__(self, b):
        r = self.memo.get(b)
        if r is None:
            d = self.Z.N.drv.get(b); r = d is not None and d[1] in ('combout', 'sumout') and bool(self.need.get(b))
            for sig in sorted(self.need[b], key=str) if r else ():
                A, (er, ez) = self.ev[sig]; w1, w0 = er.net(b); x1, x0 = ez.net(b); self.asked += 1
                if cec(A, A.OR(A.AND(w1, A.NOT(x1)), A.AND(w0, A.NOT(x0))), 0, self.sec) is not True: r = False; break
            self.memo[b] = r
        return r
def addchains(path, cells):
    """the copied cells of carry chains into the written netlist: their nets after gnd's, the cells before the first cell"""
    out = []; wires = cellsin = False
    for l in open(path).read().split('\n'):
        if not cellsin and CELL.match(l):
            for n in sorted(cells):
                P = cells[n]['ports']; ports = ['\t.' + p + '(' + em(P[p][0]) + ')' for p in DIN + ('cin', 'sharein') + LOUT if p in P]
                out.append('cyclonev_lcell_comb ' + em(n) + '(\n' + ',\n'.join(ports) + ');')
                for k in ('shared_arith', 'extended_lut', 'lut_mask'): out.append('defparam ' + em(n) + '.' + k + ' = "' + cells[n]['params'][k] + '";')
                out.append('')
            cellsin = True
        out.append(l)
        if l == 'wire gnd;' and not wires:
            out += ['wire ' + em(cells[n]['ports'][o][0]) + ';' for n in sorted(cells) for o in LOUT if o in cells[n]['ports']]; wires = True
    if not (wires and cellsin): raise SystemExit('restore.py: no place for the copied chain cells in ' + path)
    open(path, 'w').write('\n'.join(out))
def main(argv, copy_all=False):
    """copy_all (graft.py): the netlist is another RTL's, so a cell of a carry chain of the same name may do another job: no chain is
    restored in place, one the netlist does not have as built is always copied"""
    rtlp, netp, vqmin, failp, vqmout = argv[1:6]
    zeros = readzeros(argv[6] if len(argv) > 6 and argv[6] != '-' else None); gated = argv[7] if len(argv) > 7 else None; exc = argv[8] if len(argv) > 8 and argv[8] != '-' else None; good = None
    R = Side(rtlp, zeros); Z = Side(netp, zeros); RN = R.N; ZN = Z.N; st = collections.Counter()
    zh = {}
    for b in sorted(ZN.drv): zh.setdefault(Z.cone(b)[0], b)
    lc0 = len(ZN.lc); memo = {}; idx = [0]; lost = []; done = set(); inplace = set(); chain = {}; whole = {}; BITS = BDD(); links = {}; far = {}; strict = [False]
    def die(msg): raise SystemExit('restore.py: ' + msg)
    def mask(tt, k):
        m = 0
        for a in range(64):
            if tt[a & ((1 << k) - 1)]: m |= 1 << a
        return '%016X' % m
    def newcell(like, ports, params):
        net = newnet(like); inst = net + '_I'
        P = {}
        for p, (b, inv) in ports:
            P[p] = [ZN.netname(b, inv)]; ZN.rd[b].add((inst, p, 0))
        P['combout'] = [net]
        ZN.cells[inst] = {'type': LC, 'ports': P, 'params': dict(params)}
        ZN.lc.add(inst); ZN.drv[net] = (inst, 'combout'); st['cells copied from the RTL synthesis'] += 1
        return net
    def source(s):
        b, inv = RN.res(s); zb, zi = copy(b)
        if zb in CONST: return ('vcc' if CONST[zb] ^ inv ^ zi else 'gnd'), False
        return zb, inv ^ zi
    def table(n, src, tt):
        """a cell with table tt over the nets of src, written over those it depends on: (net, inverted)"""
        nets = [b for b, inv in src]; keep = sorted(set(b for b in nets if b not in CONST)); t2 = []
        for a in range(1 << len(keep)):
            val = {b: (a >> i) & 1 for i, b in enumerate(keep)}; x = 0
            for i, (b, inv) in enumerate(src):
                if (CONST[b] if b in CONST else val[b]) ^ inv: x |= 1 << i
            t2.append(tt[x])
        dep = [i for i in range(len(keep)) if any(t2[a] != t2[a ^ (1 << i)] for a in range(len(t2)))]
        t3 = [t2[sum(((a >> j) & 1) << i for j, i in enumerate(dep))] for a in range(1 << len(dep))]
        keep = [keep[i] for i in dep]; st['copied cells written over fewer nets'] += 1
        if not keep: return ('vcc' if t3[0] else 'gnd'), False
        if len(keep) == 1: return keep[0], t3 == [1, 0]
        return newcell(n, [(p, (b, False)) for p, b in zip(DIN, keep)], {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': mask(t3, len(keep))}), False
    def inz(n):
        """does the netlist have cell n of a carry chain, and every cell before it, as the RTL synthesis built them (but for what
        their inputs read)?"""
        if copy_all: return False
        if n not in whole:
            c = RN.cells[n]; zc = ZN.cells.get(n); P = c['ports']; before = [RN.drv.get(RN.res(P[p][0])[0]) for p in ('cin', 'sharein') if p in P]
            whole[n] = zc is not None and zc['type'] == LC and zc['params'] == c['params'] and set(zc['ports']) == set(P) \
                and all(zc['ports'][o] == P[o] for o in LOUT if o in P) and all(d is None or inz(d[0]) for d in before)
        return whole[n]
    def cells_before(n):
        """how many cells of its chain a carry passes to reach cell n, n itself counted"""
        if n not in far:
            P = RN.cells[n]['ports']; far[n] = 1 + max([cells_before(RN.drv[b][0]) for p in ('cin', 'sharein') if p in P for b in [RN.res(P[p][0])[0]] if b in RN.drv], default=0)
        return far[n]
    def newnet(like):
        path = like.rsplit('|', 1)[0] if '|' in like else ''
        while True:
            net = path + '|netopt_x%d' % idx[0] if path else 'netopt~x%d' % idx[0]; idx[0] += 1      # (a plain name at the top level: emit() writes it without the blank vqm.py needs)
            if net + '_I' not in ZN.cells and net not in ZN.drv and net not in ZN.alias and not ZN.rd.get(net) and net not in Z.drvany: return net
    def aschain(n):
        """cell n of a carry chain the netlist no longer has as built, copied behind copies of the cells before it: {output port: net}"""
        if n not in links:
            c = RN.cells[n]; P = c['ports']; Q = {}
            for p in DIN + ('cin', 'sharein'):
                if p not in P: continue
                if p in DIN: b, inv = source(P[p][0])
                else:
                    b, inv = RN.res(P[p][0])
                    if b not in CONST: d = RN.drv[b]; b = aschain(d[0])[d[1]]
                Q[p] = [ZN.netname(b, inv)]
            out = {o: newnet(n) for o in LOUT if o in P}; inst = next(iter(out.values())) + '_I'
            for p, ss in Q.items(): ZN.rd[ZN.res(ss[0])[0]].add((inst, p, 0))
            for o, b in out.items(): Q[o] = [b]; ZN.drv[b] = (inst, o)
            ZN.cells[inst] = {'type': LC, 'ports': Q, 'params': dict(c['params'])}; ZN.lc.add(inst); links[n] = out; st['cells of a carry chain copied as a chain'] += 1
        return links[n]
    def aslut(rb):
        """net rb of a carry chain the netlist no longer has as built, as plain logic: a sum or a carry is a function of at
        most six nets, the carry before it among them, which is made the same way (a carry net goes to one cell only)"""
        if rb in CONST: return rb, False
        if rb not in chain:
            n, o = RN.drv[rb]; c = RN.cells[n]; P = c['ports']; ins = [p for p in DIN + ('cin', 'sharein') if p in P]; tt = []
            src = [source(P[p][0]) if p in DIN else aslut(RN.res(P[p][0])[0]) for p in ins]
            for a in range(1 << len(ins)):
                val = {p: (a >> i) & 1 for i, p in enumerate(ins)}
                tt.append(cell_fn(BITS, c, val.get)[o])
            st['bits of a carry chain as plain logic'] += 1; chain[rb] = table(n, src, tt)
        return chain[rb]
    def copy(rb):
        """the netlist net (and whether inverted) that is RTL net rb, built as the RTL synthesis built it"""
        if rb in CONST: return rb, False
        r = memo.get(rb)
        if r is not None: return r
        d = RN.drv.get(rb)
        if d is None:
            k = R.launch(rb)
            if k[0] == 'zero': r = ('gnd', False)
            else:
                if rb in R.drvany and rb not in Z.drvany: die('a cone reads %s, which the netlist no longer has' % rb)
                if rb not in R.drvany and not (ZN.rd.get(rb) or rb in ZN.alias or rb in ZN.asink): die('a cone reads %s, a net the netlist does not name' % rb)
                if k[0] in ('mlab', 'dsp'): through(k[2])
                r = (rb, False)
        elif d[1] in ('cout', 'shareout') and rb in ZN.drv and Z.cone(rb)[0] == R.cone(rb)[0]: r = (rb, False)      # (a carry has one reader: its own chain's net only)
        elif d[1] not in ('cout', 'shareout') and R.cone(rb)[0] in zh: r = (zh[R.cone(rb)[0]], False); st['nets of the netlist reused (cell for cell as built)'] += 1
        elif strict[0] is False and good is not None and good(rb): r = (rb, False); st['nets of the netlist reused (as known as after the RTL synthesis)'] += 1
        else:
            n = d[0]; c = RN.cells[n]; P = c['ports']
            ins = [p for p in DIN if p in P]
            if d[1] != 'combout' or any(o in P for o in ('sumout', 'cout', 'shareout')) or 'cin' in P or 'sharein' in P:
                # a cell of a carry chain: the netlist's cell of this name, its inputs restored in place
                if not inz(n):
                    if d[1] in ('cout', 'shareout'): die('the cone needs the carry %s, which the netlist does not have as built' % rb)
                    memo[rb] = r = aslut(rb) if cells_before(n) <= SHORT else (aschain(n)[d[1]], False); return r
                memo[rb] = r = (rb, False)
                if n not in inplace:
                    inplace.add(n); st['arithmetic cells restored in place'] += 1
                    for p in sorted(P):
                        if p not in LOUT: setpin(n, p, 0)
                return r
            src = [source(P[p][0]) for p in ins]
            nets = [b for b, inv in src]
            if not any(b in CONST for b in nets) and len(set(nets)) == len(nets):
                r = (newcell(n, list(zip(ins, src)), c['params']), False)
            else: r = table(n, src, local_tt(c)[1])      # a constant or a repeated net: the table over the nets that are left
        memo[rb] = r; return r
    def setpin(cell, port, i):
        if (cell, port, i) in done: return
        done.add((cell, port, i))
        rs = RN.cells[cell]['ports'][port][i]; zs = ZN.cells[cell]['ports'][port][i]
        if Z.cone(zs)[0] == R.cone(rs)[0]: return                   # already as built
        zb, inv = source(rs)
        if ZN.res(ZN.cells[cell]['ports'][port][i]) == (zb, inv): return
        lost.append(ZN.setin(cell, port, i, zb, inv)); st['pins restored'] += 1
    def through(cell):
        c = RN.cells[cell]
        ports = ['portbaddr'] if c['type'] == 'cyclonev_mlab_cell' else [p for p in c['ports'] if p not in OUTS[c['type']] and not p.startswith(('clk', 'ena', 'aclr'))]
        for p in ports:
            for i in range(len(c['ports'].get(p, ()))): setpin(cell, p, i)
    todo = collections.OrderedDict()
    for l in open(failp):
        f = l.rstrip('\n').split('\t')
        if len(f) >= 3: todo.setdefault(f[0], []).append((f[1], int(f[2])))
    had = set(l.split('\t')[0] for l in open(gated) if '\tcut\t' in l) if gated and os.path.exists(gated) else set()       # their cones were cut short before: now in whole
    if gated: todo = gates(R, Z, todo, gated, st, die, newcell, mask)
    if exc and not copy_all: good = Good(R, Z, Rules(exc, (R, Z)), [(cell, p, i) for cell, pl in todo.items() for p, i in pl])
    cut = []
    for cell, pl in sorted(todo.items(), key=lambda x: x[0] not in had):          # (a net copied in whole serves the others too, not the other way round)
        strict[0] = cell in had
        if good is not None and not strict[0]: cut.append(cell)
        if cell not in RN.cells or cell not in ZN.cells: die('%s is not in both netlists' % cell)
        rc = RN.cells[cell]; zc = ZN.cells[cell]
        if rc['type'] == zc['type'] == 'dffeas':                    # the controls ctl.py added go, one it took away comes back
            for p in sorted((set(zc['ports']) - set(rc['ports'])) & CONTROLS): lost.append(ZN.delin(cell, p)); st['register inputs taken away again'] += 1
            for p in sorted((set(rc['ports']) - set(zc['ports'])) & CONTROLS): zc['ports'][p] = ['gnd']; ZN.rd['gnd'].add((cell, p, 0))
        if rc['type'] != zc['type'] or {p: len(v) for p, v in rc['ports'].items()} != {p: len(v) for p, v in zc['ports'].items()}:
            die('%s does not have the same pins in both netlists' % cell)
        if rc['type'] == 'dffeas':
            st['registers restored'] += 1
            for p in sorted(rc['ports']):
                if p == 'q' or p in CLOCK_PORTS or p in ASYNC_PORTS['dffeas']: continue
                setpin(cell, p, 0)
        else:
            st['memory, DSP and other pins asked for'] += len(pl)
            for p, i in pl: setpin(cell, p, i)
    if gated and cut:
        with open(gated, 'a') as o: o.write(''.join('%s\tcut\t0\n' % c for c in sorted(cut)))
    st['cells removed (nothing reads them any more)'] = ZN.sweep(lost)
    new = [n for n in ZN.cells if ZN.cells[n]['type'] == LC and any(n == next(iter(o.values())) + '_I' for o in links.values())]
    for n in new:                                                     # the last cells' carries go nowhere
        P = ZN.cells[n]['ports']
        for o in LOUT:
            if o in P and ZN.unread(P[o][0]): del ZN.drv[P.pop(o)[0]]
        if not any(o in P for o in LOUT): die('a copied cell of a chain that nothing reads: %s' % n)
    if new: st['cells of chains removed (nothing reads them any more)'] = ZN.final_sweep()
    ZN.loopcheck()
    for k in sorted(st): print('%6d  %s' % (st[k], k))
    kept = {n: ZN.cells.pop(n) for n in new}                          # nl.py's writer knows new plain cells only
    print(emit(ZN, netp, vqmin, vqmout)); ZN.cells.update(kept)
    if new: addchains(vqmout, kept)
    if gated: print('restore: %d pins behind a gate (%d tables, %d new cells)' % (st['pins behind a gate'], st['drivers that take the gate into their table'], st['new cells for a gate']))
    print('restore: %d registers and %d other pins asked for, %d pins restored with %d cells copied from the RTL synthesis, %d of carry chains and %d arithmetic cells restored in place, '
          '%d cells removed; logic cells %d -> %d'
          % (st['registers restored'], st['memory, DSP and other pins asked for'], st['pins restored'], st['cells copied from the RTL synthesis'], st['cells of a carry chain copied as a chain'],
             st['arithmetic cells restored in place'], st['cells removed (nothing reads them any more)'], lc0, len(ZN.lc)))
if __name__ == '__main__': main(sys.argv)
