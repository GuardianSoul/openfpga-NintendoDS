#!/usr/bin/env python3
"""twoclock.py NET.pkl EXC.txt: do the paths build_ds.sh gives two clocks really have two?

NET.pkl is the RTL synthesis's netlist, EXC.txt the constraints as the timing analyzer read them. For each entry of LIST
the registers TO take data made from the registers FROM; the constraint gives that path a second clock. Proven here:

    at a clock edge where a register of FROM may change, no register of TO takes its data at the next edge
    (its enable is off, or its clear is on, and neither depends on FROM),

so what a register of FROM launches is taken two edges later at the earliest. The proof needs a few facts about the control
registers (never two states at once; the divider runs only in the state that waits for it). They hold at power-up and,
if they hold before an edge, after it: induction over the registers' real next-state functions, as BDDs over everything
these read, all of it free. Then the constraint's registers are compared with the ones proven. An entry no constraint names is left out. xrob.py carries the result over
to the final netlist: no register may become less defined there while FROM changes than it is here. Exit 1 if anything
fails."""
import sys, os, re, itertools
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import nl, xrob
from nl import NL, BDD, LOUT, CONST, cell_fn
FE = r'^core_top:ic\|nds_top:ds\|nds_gpu3d:g_3d\.u_gpu3d\|gpu3d_raster:u_raster\|gpu3d_front:u_front\|'
DV = FE + r'gpu3d_div4:g_dsep\.(?:g_ep[cd]\.)?u_epdiv\|'                                          # (the inner block: the sources between #4670 and #4681)
LIST = [{'name': 'gpu3d_front: the coverage divider\'s operands (its start is two clocks after they load, its first step three)',
         # (each operand by the names it has: with gpu3d_front's SD1 the sign, ylen and xlen come from ep_sub, ep_ylen and ed_den, which load in SS_EP as ep_sx does)
         'from': [FE + r'ep_sx\[\d+\]$', FE + r'ep_neg$', FE + r'(?:ps_neg|ep_sub)$', FE + r'(?:ps|ep)_ylen\[\d+\]$', FE + r'(?:ps_xlen|ed_den)\[\d+\]$'],
         # (3D rule 32 divides ylen by xlen - 1 only: the numerator's sign and a Negative edge's - 1 are gone then, both; one of them alone is a new name)
         'or none': [FE + r'ep_neg$', FE + r'(?:ps_neg|ep_sub)$'], 'to': [DV + r'r\[\d+\]$', DV + r'n_lo\[\d+\]$'],
         'states': FE + r'ss\.SS_(?!IDLE$)\w+$', 'busy': FE + r'ss\.SS_IDLE$', 'then': [(FE + 'ed_start$', FE + r'ss\.SS_EPW$'), (DV + 'busy$', FE + r'ss\.SS_EPW$')]}]
class Proof:
    def __init__(self, N):
        self.N = N; self.reg = {}; self.B = BDD(6000000); self.no = {}; self.memo = {}
        for n, c in N.cells.items():
            if c['type'] == 'dffeas': self.reg[c['ports']['q'][0]] = n
    def var(self, x): return self.B.var(self.no.setdefault(x, len(self.no)))
    def net(self, s, leaf, tag):
        """the BDD of a net; leaf(b) gives the ones the logic starts from"""
        b, i = self.N.res(s); v = CONST[b] if b in CONST else self.at(b, leaf, tag); return self.B.NOT(v) if i else v
    def at(self, b, leaf, tag):
        k = (tag, b)
        if k not in self.memo:
            if b in self.N.drv and (tag != 'sums free' or self.N.drv[b][1] == 'combout'):
                n, p = self.N.drv[b]; c = self.N.cells[n]
                for q, v in cell_fn(self.B, c, lambda q: self.net(c['ports'][q][0], leaf, tag) if q in c['ports'] else None).items(): self.memo[tag, c['ports'][q][0]] = v
            else: self.memo[k] = leaf(b)
        return self.memo[k]
    def pin(self, x, p, off, leaf=None, tag='now'):
        """the value of a register's control or data input; off if it has none"""
        P = self.N.cells[self.reg[x]]['ports']; return self.net(P[p][0], leaf or self.var, tag) if p in P else off
    def next(self, x, tag='now'):
        B = self.B; q = self.var(x); pin = lambda p, off: self.pin(x, p, off, None, tag); return B.ite(pin('ena', 1), B.ite(pin('sclr', 0), 0, B.ite(pin('sload', 0), pin('asdata', 0), pin('d', 0))), q)
    def moves(self, x):
        """where a register may change: its enable is on. The synthesis can also put a single register's hold in front of its data
        (ep_neg, gate of 69655959a); without an enable it is where the next value is not the one it holds, whatever its adders give"""
        return self.pin(x, 'ena', 1) if 'ena' in self.N.cells[self.reg[x]]['ports'] else self.B.XOR(self.next(x, 'sums free'), self.var(x))
    def reads(self, x, ports):
        """the nets the logic in front of these inputs starts from"""
        P = self.N.cells[self.reg[x]]['ports']; st = [self.N.res(P[p][0])[0] for p in ports if p in P]; seen = set(); out = set()
        while st:
            b = st.pop()
            if b in seen or b in CONST: continue
            seen.add(b)
            if b in self.N.drv: st += [self.N.res(ss[0])[0] for p, ss in self.N.cells[self.N.drv[b][0]]['ports'].items() if p not in LOUT]
            else: out.add(b)
        return out
def check(N, e, exc, say):
    P = Proof(N); B = P.B; find = lambda r: sorted(x for x in P.reg if re.search(r, x)); bad = []
    def must(ok, what):
        if not ok: bad.append(what); say('  NOT SO: ' + what)
    fr, to = sorted(set().union(*map(find, e['from']))), sorted(set().union(*map(find, e['to']))); states = find(e['states'])
    base = lambda S: {x.split('~')[0] for x in S or ()}
    mine = [x for x in exc if x['kind'] == 'multicycle_path' and base(x['tnode']) & set(to) and base(x['fnode']) & set(fr)]
    if not mine: say('%s: no constraint' % e['name']); return None
    none = [r for r in e.get('or none', ()) if not find(r)]; none = none if len(none) == len(e.get('or none', ())) else []
    if none: say('  not in this netlist, so nothing launches there: ' + ', '.join(r.replace(FE, '').rstrip('$') for r in none))
    for r in e['from'] + e['to']: must(find(r) or r in none, 'registers ' + r)
    then = [(a, b) for x, y in e['then'] for a in find(x) for b in find(y)]; must(len(then) == len(e['then']) and len(states) > 1 and len(find(e['busy'])) == 1, 'the control registers are there')
    then += [(a, b) for a in states for b in find(e['busy'])]          # the synthesis codes a state machine's first state as 0 in a bit that is 1 in every other
    if bad: return bad
    ctl = sorted({*states, *itertools.chain(*then)}); clk = {tuple(N.res(s) for s in N.cells[P.reg[x]]['ports']['clk']) for x in [*fr, *to, *ctl]}; must(len(clk) == 1, 'one clock')
    must(not any(p in N.cells[P.reg[x]]['ports'] for x in [*fr, *to, *ctl] for p in ('clrn', 'prn', 'aload')), 'no asynchronous input')
    must(all(N.cells[P.reg[x]]['params'].get('power_up', 'low') == 'low' for x in ctl), 'the control registers start at 0')
    pairs = list(itertools.combinations(states, 2)); inv = 1
    for a, b in pairs: inv = B.AND(inv, B.NOT(B.AND(P.var(a), P.var(b))))
    for a, b in then: inv = B.AND(inv, B.OR(B.NOT(P.var(a)), P.var(b)))
    nx = {x: P.next(x) for x in ctl}
    for a, b in pairs: must(B.AND(inv, B.AND(nx[a], nx[b])) == 0, 'never both: %s, %s' % (a, b))
    for a, b in then: must(B.AND(inv, B.AND(nx[a], B.NOT(nx[b]))) == 0, '%s only with %s' % (a, b))
    # one clock on: the control registers as they are after the edge, everything else free
    later = lambda b: nx[b] if b in nx else P.var("later " + b)
    moves = {P.moves(f) for f in fr}; takes = {}
    for t in to: takes.setdefault(B.AND(P.pin(t, 'ena', 1, later, 'later'), B.NOT(P.pin(t, 'sclr', 0, later, 'later'))), t)
    for t in to: must(not P.reads(t, ('ena', 'sclr', 'sload')) & set(fr), 'the controls of %s do not depend on what launches' % t)
    for t in takes: must(all(B.AND(inv, B.AND(m, t)) == 0 for m in moves), '%s takes nothing at the edge after a change' % takes[t])
    must(any(B.AND(inv, m) != 0 for m in moves) and any(B.AND(inv, t) != 0 for t in takes), 'the launch registers can change and the others can take (otherwise nothing is shown)')
    # the constraint names just these registers
    for x in mine: must(base(x['fnode']) <= set(fr) and base(x['tnode']) <= set(to) and (x['val'] == 2 and '-setup' in x['opts'] or x['val'] == 1 and '-hold' in x['opts']), 'the constraint names only proven registers, for two clocks: %s' % ' '.join(x['opts']))
    say('%s: %d registers launch, %d take; %d facts about %d control registers hold from power-up on; %d constraints; %s' % (e['name'], len(fr), len(to), len(pairs) + len(then), len(ctl), len(mine), 'NOT PROVEN' if bad else 'two clocks proven'))
    return bad
def names():
    """what the check goes by, for names.py: (text, what must be there: patterns of whole names)"""
    return [(e['name'].split(' (')[0], x) for e in LIST for x in [*e['from'], *e['to'], e['states'], e['busy'], *(y for p in e['then'] for y in p)]]
def main(argv):
    N = NL(argv[1]); exc = xrob.Rules(argv[2], ()).exc; res = [check(N, e, exc, print) for e in LIST]; bad = any(res)
    print('paths given two clocks: %d of %d groups constrained, each proven to have them; RESULT PASS' % (sum(r is not None for r in res), len(LIST)) if not bad else 'paths given two clocks: RESULT FAIL'); sys.exit(1 if bad else 0)
if __name__ == '__main__': main(sys.argv)
