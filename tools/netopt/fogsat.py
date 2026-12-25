#!/usr/bin/env python3
"""The fog density's clear straight from registers: an exact step for one place in gpu3d_fpass.

gpu3d_fpass takes a pixel's fog density as T0 + floor((T1 - T0) * f / 2^17), with T0 and T1 in 0..127 and the fraction
f below 2^17 (off the table it is T0), and makes a density of 127 or more 128: one net X clears fog_dt[6:0] and is the
data of fog_dt[7]. The synthesis builds X behind the multiplier and the adder, all in one clock: the path that failed
in placed fits. The sum lies between T0 and T1; for T1 > T0 it stays below T1, for T1 < T0 and f > 0 below T0. So

    X = (T0 = 127) and (off the table or T1 = 127 or f = 0),

three cells deep from the registers in front of the multiplier.

fogsat.py IN.pkl IN.vqm OUT.vqm          finds X, the multiplier and its nets from the registers fog_dt and writes the
                                         netlist with the new logic; exit 1 if anything is not just as described here
fogsat.py prove IN.pkl OUT.pkl A.pkl B.pkl
                                         seqeq.py cannot prove this step: it takes a multiplier's outputs for unknown
                                         nets. So: the cells behind X in both netlists, evaluated for every T0, T1, f
                                         and table bit (2^32 cases), with the multiplier as the product its parameters
                                         and pins say, against each other and against the source's formula. All they
                                         read has to be registers. Then it writes both netlists with X cut, the
                                         output of one and the same register: that all the rest is the same is for
                                         seqeq.py A.pkl B.pkl to prove."""
import sys, os, re, pickle
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, LC, LOUT, DIN, CONST, cell_fn, emit
FB, TB = 17, 7                                                    # bits of f, of T0 and T1
# the multiplier: resulta = ax * (ay - az), ax without a sign, no register inside
MAC = {'operation_mode': 'M18X18_FULL', 'operand_source_max': 'INPUT', 'operand_source_may': 'PREADDER', 'preadder_subtract_a': 'true', 'signed_max': 'false', 'signed_may': 'true',
       'use_chainadder': 'false', 'enable_double_accum': 'false', 'load_const_value': '0', 'ay_use_scan_in': 'false', 'ax_width': '17', 'ay_scan_in_width': '17', 'az_width': '17', 'result_a_width': '64'}
def need(ok, what):
    if not ok: print('fogsat: not as expected: ' + what); print('RESULT FAIL'); sys.exit(1)
def cone(N, x):
    """the logic behind the net x: its nets, the ones behind before the ones in front, the nets it starts from, the multipliers in it"""
    order = []; leaves = set(); macs = set(); done = set(); at = {}
    for n, c in N.cells.items():
        if c['type'] == 'cyclonev_mac':
            for i, b in enumerate(c['ports'].get('resulta', ())): at[b] = (n, len(c['ports']['resulta']) - 1 - i)
    def walk(b):
        if b in done or b in CONST: return
        done.add(b)
        if b in N.drv:
            for p, ss in N.cells[N.drv[b][0]]['ports'].items():
                if p not in LOUT: walk(N.res(ss[0])[0])
            order.append(b)
        elif b in at:
            macs.add(at[b][0]); order.append(b)
            for p, ss in N.cells[at[b][0]]['ports'].items():
                if p != 'resulta':
                    for s in ss[-17:]: walk(N.res(s)[0])          # the bits below the parameters' widths; multiplier() checks those
        else: leaves.add(b)
    walk(x); return order, leaves, macs, at
class Place:
    """X, T0 and the table bit, all from the registers fog_dt[7:0]"""
    def __init__(self, N):
        R = {}
        for n, c in N.cells.items():
            m = re.search(r'\|gpu3d_fpass:u_fpass\|fog_dt\[(\d)\]$', c['ports']['q'][0]) if c['type'] == 'dffeas' else None
            if m: R[int(m.group(1))] = n
        need(sorted(R) == list(range(8)), 'the registers fog_dt[7:0]'); self.regs = [R[i] for i in range(8)]
        pin = lambda i, p: N.res(N.cells[R[i]]['ports'].get(p, ['gnd'])[0])
        self.x, inv = pin(7, 'd'); need(not inv and self.x in N.drv, 'the data of fog_dt[7]')
        need(all(pin(i, 'sclr') == (self.x, False) for i in range(7)), 'the clear of fog_dt[6:0]')
        self.spec, inv = pin(0, 'sload'); need(not inv and all(pin(i, 'sload') == (self.spec, False) for i in range(7)), 'the load of fog_dt[6:0]')
        self.t0 = [pin(i, 'asdata')[0] for i in range(TB)]; need(not any(pin(i, 'asdata')[1] for i in range(TB)) and len(set(self.t0)) == TB, 'the load data of fog_dt[6:0]')
        self.clk = N.cells[R[0]]['ports']['clk']
def multiplier(N, P, macs):
    """T1 and f from the multiplier's pins"""
    need(len(macs) == 1, 'one multiplier behind the clear'); c = N.cells[next(iter(macs))]; p = c['ports']
    bad = [k for k, v in MAC.items() if c['params'].get(k) != v] + [k for k, v in c['params'].items() if k.endswith('clock') and v != 'NONE']; need(not bad, 'the multiplier\'s parameters ' + ' '.join(bad))
    need(set(p) == {'ax', 'ay', 'az', 'negate', 'sub', 'resulta'} and all(CONST.get(p[q][0]) == 0 for q in ('negate', 'sub')), 'the multiplier\'s ports')
    def bits(q): return [N.res(s) for s in reversed(p[q])][:17]
    ax, ay, az = bits('ax'), bits('ay'), bits('az')
    need(all(b not in CONST and not i for b, i in ax) and len({b for b, i in ax}) == FB, 'the fraction')
    need(all(CONST.get(b) == i for b, i in ay[TB:] + az[TB:]), 'the upper bits of T0 and T1'); need(az[:TB] == [(b, False) for b in P.t0], 'T0 at the multiplier')
    need(not any(i or b in CONST for b, i in ay[:TB]) and len({b for b, i in ay[:TB]}) == TB, 'T1')
    return [b for b, i in ay[:TB]], [b for b, i in ax]
def build(argv):
    N = NL(argv[1]); P = Place(N); order, leaves, macs, at = cone(N, P.x); t1, f = multiplier(N, P, macs); need(leaves == {*P.t0, *t1, *f, P.spec}, 'what the clear depends on')
    head = N.drv[P.x][0]; need(N.pure(head), 'the cell that gives the clear'); path = P.x.rsplit('|', 1)[0] + '|'; n0 = len(N.lc); new = []
    def cell(fn, nets):
        """a new cell: fn over the list of its inputs' values"""
        k = len(new); out = path + 'netopt_f%d' % k; inst = out + '_I'; need(inst not in N.cells and out not in N.drv and out not in N.alias and not N.rd.get(out), 'the name ' + out)
        N.cells[inst] = {'type': LC, 'ports': {**{p: [b] for p, b in zip(DIN, nets)}, 'combout': [out]}, 'params': {'shared_arith': 'off', 'extended_lut': 'off', 'lut_mask': mask(fn, len(nets))}}
        N.lc.add(inst); N.drv[out] = (inst, 'combout'); new.append(inst)
        for p, b in zip(DIN, nets): N.rd[b].add((inst, p, 0))
        return out
    def mask(fn, k): return '%016X' % sum(bool(fn([a >> i & 1 for i in range(k)])) << a for a in range(64))
    none = lambda v: not any(v)
    z = [cell(none, f[:6]), cell(none, f[6:12]), cell(none, f[12:])]; k = cell(all, t1[:6]); t = cell(all, P.t0[:4])
    m = cell(lambda v: v[0] or v[1] and v[2] and v[3] or v[4] and v[5], [P.spec, *z, k, t1[6]])
    lost = [N.delin(head, p) for p in DIN if p in N.cells[head]['ports']]; last = [*P.t0[4:], t, m]
    N.cells[head]['ports'] = {**{p: [b] for p, b in zip(DIN, last)}, 'combout': [P.x]}; N.cells[head]['params'].update(lut_mask=mask(all, len(last)), extended_lut='off')
    for p, b in zip(DIN, last): N.rd[b].add((head, p, 0))
    N.sweep(lost)
    # the adder's top bits nobody reads any more, from the top down
    for b in reversed(order):
        d = N.drv.get(b)
        if d is None or N.pure(d[0]): continue
        c = N.cells[d[0]]; outs = [(p, c['ports'][p][0]) for p in LOUT if p in c['ports']]
        for p, o in outs:
            if N.unread(o) and p != 'sumout': del c['ports'][p]; N.drv.pop(o)
        if all(N.unread(o) for p, o in outs):
            for p in [p for p in c['ports'] if p not in LOUT]: N.delin(d[0], p)
            for p, o in outs: N.drv.pop(o, None)
            N.lc.discard(d[0]); del N.cells[d[0]]
    N.loopcheck(); st = emit(N, argv[1], argv[2], argv[3]); pickle.dump({'new': new, 'head': [head]}, open(argv[3] + '.kinds', 'wb'))
    print(st); print('fog density: the clear of fog_dt[6:0] and the data of fog_dt[7] from registers instead of behind the multiplier; logic cells %d -> %d' % (n0, len(N.lc)))
# the proof: one bit of a Python integer for each case
class V:
    __slots__ = ('x',)
    def __init__(self, x): self.x = x
class Lanes:
    """the operations cell_fn uses, on 2^bits cases at once; 0 and 1 are the constants, a V is a value for each case"""
    def __init__(self, bits): self.one = (1 << (1 << bits)) - 1; self.bits = bits
    def raw(self, v): return v.x if isinstance(v, V) else self.one if v else 0
    def val(self, x): return 0 if x == 0 else 1 if x == self.one else V(x)
    def ite(self, f, g, h):
        if not isinstance(f, V): return g if f else h
        if g is h: return g
        g, h = self.raw(g), self.raw(h); return self.val(h ^ (f.x & (g ^ h)))
    def NOT(self, f): return self.val(self.one ^ f.x) if isinstance(f, V) else 1 - f
    def XOR(self, f, g): return self.ite(f, self.NOT(g), g)
    def AND(self, f, g): return self.ite(f, g, 0)
    def OR(self, f, g): return self.ite(f, 1, g)
    def bit(self, k):
        """bit k of the case's number"""
        b = bytes([(0xAA, 0xCC, 0xF0)[k]]) * (1 << (self.bits - 3)) if k < 3 else (bytes(1 << (k - 3)) + b'\xff' * (1 << (k - 3))) * (1 << (self.bits - 1 - k))
        return V(int.from_bytes(b, 'little'))
def runs(d):
    """[(first f, last f, floor(d * f / 2^17))]: the value only goes one way as f grows, so equal at both ends is equal between them"""
    out = []; a = 0; end = (1 << FB) - 1
    while a <= end:
        v = d * a >> FB; b = end if d == 0 else min(end, (((v + 1) << FB) + d - 1) // d - 1 if d > 0 else (v << FB) // d)
        assert b >= a and d * b >> FB == v and (b == end or d * (b + 1) >> FB != v); out.append((a, b, v)); a = b + 1
    return out
def prove(argv):
    A, B = NL(argv[2]), NL(argv[3]); PA, PB = Place(A), Place(B); need((PA.x, PA.t0, PA.spec, PA.regs, PA.clk) == (PB.x, PB.t0, PB.spec, PB.regs, PB.clk), 'the same registers and nets in both')
    oa, la, ma, at = cone(A, PA.x); ob, lb, mb, _ = cone(B, PB.x); t1, f = multiplier(A, PA, ma); inputs = [*PA.t0, *t1, *f, PA.spec]
    need(la == lb == set(inputs) and len(la) == len(inputs) == 2 * TB + FB + 1 and not mb, 'both clears depend on T0, T1, f and the table bit alone')
    for N in (A, B): q = {c['ports']['q'][0] for c in N.cells.values() if c['type'] == 'dffeas'}; need(set(inputs) <= q, 'T0, T1, f and the table bit are registers')
    L = Lanes(TB + FB); size = 1 << (FB - 3); fixed = {b: L.bit(i) for i, b in enumerate(f)}; fixed.update((b, L.bit(FB + i)) for i, b in enumerate(t1)); prod = {}; cases = high = 0
    used = sorted({at[b][1] for b in oa if b in at})
    def product(d, k):
        """bit k of d * f for every f, k = 17..24: a bit of floor(d * f / 2^17)"""
        if (d, k) not in prod:
            for j in used: need(FB <= j < FB + 8, 'the product\'s bits that are read')
            R = runs(d)
            for j in used: prod[d, j] = sum(((1 << (b - a + 1)) - 1) << a for a, b, v in R if v >> (j - FB) & 1).to_bytes(size, 'little')
        return prod[d, k]
    def evaluate(N, order, val):
        cells = {}
        def get(s): b, i = N.res(s); v = CONST[b] if b in CONST else val[b]; return L.NOT(v) if i else v
        for b in order:
            if b in val: continue
            n, p = N.drv[b]
            if n not in cells: cells[n] = cell_fn(L, N.cells[n], lambda q: get(N.cells[n]['ports'][q][0]) if q in N.cells[n]['ports'] else None)
            val[b] = cells[n][p]
        return L.raw(val[PA.x])
    for T0 in range(1 << TB):
        start = dict(fixed); start.update((b, T0 >> i & 1) for i, b in enumerate(PA.t0)); mult = dict(start)
        for b in oa:
            if b in at: mult[b] = L.val(int.from_bytes(b''.join(product(T1 - T0, at[b][1]) for T1 in range(1 << TB)), 'little'))
        source = sum(sum(((1 << (b - a + 1)) - 1) << a for a, b, v in runs(T1 - T0) if T0 + v & 255 >= 127) << (T1 << FB) for T1 in range(1 << TB))
        for spec in (0, 1):
            want = (L.one if T0 >= 127 else 0) if spec else source
            a, b = evaluate(A, oa, {**mult, PA.spec: spec}), evaluate(B, ob, {**start, PA.spec: spec}); cases += L.one.bit_length(); high += want.bit_count()
            if not a == want == b: print('T0 %d, table bit %d: %d cases differ from the source in the first netlist, %d in the second' % (T0, spec, (a ^ want).bit_count(), (b ^ want).bit_count())); print('RESULT FAIL'); sys.exit(1)
    for N, out in ((A, argv[4]), (B, argv[5])):
        del N.cells[N.drv[PA.x][0]]; N.cells['netopt_cut~I'] = {'type': 'dffeas', 'ports': {'d': ["1'b0"], 'clk': list(PA.clk), 'q': [PA.x]}, 'params': {'is_wysiwyg': 'true', 'power_up': 'low'}}
        pickle.dump((N.cells, N.alias), open(out, 'wb'))
    print('fog density: %d cases, %d of them with the clear on, the same in both netlists and in the source\'s formula: RESULT PASS' % (cases, high))
if __name__ == '__main__': prove(sys.argv) if sys.argv[1] == 'prove' else build(sys.argv)
