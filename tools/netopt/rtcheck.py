#!/usr/bin/env python3
"""rtcheck.py PROVEN.pkl READBACK.pkl: is the netlist quartus_map now holds the netlist that was proven?
PROVEN is the optimized netlist as proven equivalent to the normal flow's (PLL atoms still in it, original names).
READBACK is quartus_cdb --vqm of the project after quartus_map read the netlist in place of the RTL.
quartus_map tidies what it reads: it folds constants through logic cells, drops a register's synchronous clear or
load that is tied off, and removes logic and registers that no pin, RAM, DSP or other register can see. The same
is worked out here on PROVEN (constants folded, what is then unread marked), and the rest must be in READBACK once
each: every logic cell with the same functions of the same nets (an adder cell
whose carry is unread may be a plain cell with its sum), every register, RAM, MLAB, DSP and DDIO atom with
the same parameters and input signals (net and polarity), the PLL atoms, now elaborated from RTL, with the same
parameters and connections. A pin the normal flow leaves undriven must read back as it does there (a plain constant
assignment, no buffer primitive); nothing may be added. A register quartus_map removed as stuck (its data input a constant 0: zero from power-up on) is
accepted only as such and counted in the output. Exit 1 on any other difference."""
import sys, os, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, BDD, cell_fn, OUTS, CONST, DIN, LOUT, LC
A = NL(sys.argv[1]); B = NL(sys.argv[2])
def g(t):
    k = t.rfind('|'); return (t[:k].replace('[', '_').replace(']', '') + t[k:]) if k > 0 else t
def ispll(t): return 'pll' in t
def pkey(n): return ('audio' if 'audio' in n else 'core', n.split('|')[-1].replace('_I', '').rstrip('~'))
def key(n):
    """a cell's name on either side: the reader adds _I to the instance names it takes over, and the writer calls an
    instance NAME~I when a net has the atom's own name (vqmfix.py writes RAM, MLAB, DDIO and DSP atoms as NAME)"""
    n = g(n)
    while n.endswith('_I'): n = n[:-2]
    if n.endswith('~I'): n = n[:-2]
    return n
def drivers(N):
    """net -> (cell key, port, index); nets are named differently after the read-back, their drivers are not"""
    d = {}
    for n, c in N.cells.items():
        if ispll(c['type']): continue
        for p in OUTS.get(c['type'], ()):
            for i, x in enumerate(c['ports'].get(p, ())): d[N.res(x)[0]] = (key(n), p, i)
    for n in sorted((n for n, c in N.cells.items() if ispll(c['type'])), key=pkey):      # PLL atoms: any net nothing else drives
        for p in sorted(N.cells[n]['ports']):
            for i, x in enumerate(N.cells[n]['ports'][p]):
                b = N.res(x)[0]
                if b not in d and b not in CONST and ('|' in b): d[b] = ('pll',) + pkey(n) + (p, i)
    return d
da = drivers(A); db = drivers(B)
# a constant that feeds a register, RAM or DSP input is, in a written netlist, a net driven by a logic cell without
# inputs (quartus_map's "~GND" cell): on either side that net is the constant
def constcells(N):
    k = {}
    for c_ in N.cells.values():
        if c_['type'] == 'cyclonev_lcell_comb' and 'combout' in c_['ports'] and not any(p in c_['ports'] for p in DIN + ('cin', 'sharein')):
            m_ = c_['params'].get('lut_mask', '').upper()
            if m_ and m_.strip('0') == '': k[c_['ports']['combout'][0]] = 0
            elif m_ and m_.strip('F') == '': k[c_['ports']['combout'][0]] = 1
    return k
KN = {id(A): constcells(A), id(B): constcells(B)}
def canon(N, d, s):
    b, inv = N.res(s)
    if b in CONST: return ('const', CONST[b] ^ (1 if inv else 0))
    if b in KN[id(N)]: return ('const', KN[id(N)][b] ^ (1 if inv else 0))
    if '_unconnected_wire_' in b: return ('pad',)             # the writer's filler for a port position the atom does not use
    return (d[b] if b in d else ('net', g(b)), inv)
def same(sa, sb, ty=None, port=None, clk=()):
    """position by position. A position the atom does not use (the writer's filler on the proven side) may be a filler
    on the other side too, or one of the tie-offs quartus_map is known to make of it, each the same function:
      DSP atom, clk: an unconnected clock tied low (no register of the atom is on it, or it would be connected)
      DSP atom, aclr: an unconnected clear tied low (never clears, as unconnected)
      DSP atom, ena: the enable of a clock that is not connected, tied to anything (nothing is clocked by it)
    Anything else is a difference."""
    if len(sa) != len(sb): return False
    for i, (x, y) in enumerate(zip(sa, sb)):
        if x == y: continue
        if x == ('pad',) and ty == 'cyclonev_mac' and y[0] == 'const':
            bit = len(sa) - 1 - i
            if port in ('clk', 'aclr') and y[1] == 0: TIE[(ty, port)] += 1; continue
            if port == 'ena' and bit < len(clk) and clk[len(clk) - 1 - bit][0] in ('pad', 'const'): TIE[(ty, port)] += 1; continue
        return False
    return True
TIE = collections.Counter()
def index(N):
    ix = {}; pl = {}
    for n, c in N.cells.items():
        if ispll(c['type']): pl[pkey(n)] = n; continue
        k = (c['type'], key(n))
        assert k not in ix, ('two cells with one name', n)
        ix[k] = n
    return ix, pl
ia, pa = index(A); ib, pb = index(B)
def par(c): return {k: v.lower() if k == 'mixed_port_feed_through_mode' else v.replace('db/', '').replace('mif/', '') for k, v in c['params'].items()}
# nets of PROVEN that are constant: those of tables without inputs, and what is constant once constants are folded; registers stuck at 0.
# A table without inputs that only holds clock enables at 1 is gone after the read-back (#4711: the step of obs.py found that an enable makes no
# difference): each of its readers is compared with the constant, like those of ~GND, so the table itself may be missing
KC = dict(KN[id(A)]); NT = len(KC); STUCK = []
def canonA(s):
    b, inv = A.res(s)
    if b in KC: return ('const', KC[b] ^ (1 if inv else 0))
    return canon(A, da, s)
def plain(c): return c['type'] == LC and set(c['ports']) & set(LOUT) == {'combout'} and 'cin' not in c['ports'] and 'sharein' not in c['ports']
def lut_fold(c):
    """a plain LUT of PROVEN with constants folded: (its constant value or None, the nets it still depends on)"""
    P = c['ports']; lit = {p: canonA(P[p][0]) for p in DIN if p in P}; base = {}
    for p in lit:
        if lit[p][0] != 'const': base[repr(lit[p][0])] = A.res(P[p][0])[0]
    nets = sorted(base); Bm = BDD(100000)
    def I(p):
        if p not in lit: return None
        v = lit[p]
        if v[0] == 'const': return v[1]
        f = Bm.var(nets.index(repr(v[0]))); return Bm.NOT(f) if v[1] else f
    f = cell_fn(Bm, c, I)['combout']
    if f in (0, 1): return f, set()
    sup = set(); stk = [f]; seen = set()
    while stk:
        x = stk.pop()
        if x < 2 or x in seen: continue
        seen.add(x); v, lo, hi = Bm.n[x]; sup.add(base[nets[v]]); stk += [lo, hi]
    return None, sup
def hasconst(c): return any(canonA(c['ports'][p][0])[0] == 'const' for p in DIN if p in c['ports'])
changed = True
while changed:
    changed = False
    for n in A.lc:
        c = A.cells[n]
        if not plain(c) or c['ports']['combout'][0] in KC or not hasconst(c): continue
        v, sup = lut_fold(c)
        if v is not None: KC[c['ports']['combout'][0]] = v; changed = True
    for n, c in A.cells.items():
        if c['type'] != 'dffeas' or c['ports']['q'][0] in KC: continue
        P = c['ports']
        if any(p in P for p in ('prn', 'aload', 'sload', 'asdata')): continue
        if 'd' in P and canonA(P['d'][0]) == ('const', 0): KC[P['q'][0]] = 0; STUCK.append(n); changed = True
live = set(); seen_ = set(); stk_ = []
def use(b):
    if b in KC or b in CONST or b in seen_: return
    seen_.add(b); stk_.append(b)
regq = {c['ports']['q'][0]: n for n, c in A.cells.items() if c['type'] == 'dffeas'}
for n, c in A.cells.items():
    if c['type'] in (LC, 'dffeas'): continue
    for p, ss in c['ports'].items():
        if p not in OUTS.get(c['type'], ()):
            for x in ss: use(A.res(x)[0])
for b in A.asink: use(b)
while stk_:
    b = stk_.pop(); d = A.drv.get(b); n = d[0] if d else regq.get(b)
    if n is None or n in live: continue
    live.add(n); c = A.cells[n]
    if plain(c) and hasconst(c):
        for b2 in lut_fold(c)[1]: use(b2)
    else:
        for p, ss in c['ports'].items():
            if p not in OUTS.get(c['type'], ()):
                for x in ss: use(A.res(x)[0])
def regsig(c, cf):
    """a register's inputs with a tied-off synchronous clear, load or enable read as absent"""
    P = c['ports']
    def k(p, dflt): return cf(P[p][0]) if p in P else dflt
    sl = k('sload', ('const', 0))
    return (k('d', ('const', 0)), k('ena', ('const', 1)), k('sclr', ('const', 0)), sl, None if sl == ('const', 0) else k('asdata', None),
            tuple(sorted((p, tuple(cf(x) for x in P[p])) for p in P if p not in ('d', 'ena', 'sclr', 'sload', 'asdata', 'q'))))
def same_lc(ca, cb, cp=None):
    """two logic cells: the same outputs as the same functions of the same nets. quartus_map moves inversions between
    a cell's mask and its inputs and drops an input a mask does not use, so masks and port lists are not compared"""
    oa = set(ca['ports']) & set(LOUT); ob = set(cb['ports']) & set(LOUT)
    if not ob <= oa or any(ca['ports'][o][0] in seen_ for o in oa - ob): return False      # only an output nothing reads may go
    if ca['params'].get('shared_arith') != cb['params'].get('shared_arith'): return False
    la = {p: canonA(ca['ports'][p][0]) for p in DIN + ('cin', 'sharein') if p in ca['ports']}
    lb = {p: canon(B, db, cb['ports'][p][0]) for p in DIN + ('cin', 'sharein') if p in cb['ports']}
    nets = sorted(set(repr(v[0]) for v in list(la.values()) + list(lb.values()) if v[0] != 'const'))
    Bm = BDD(200000)
    def mk(lit):
        def I(p):
            if p not in lit: return None
            v = lit[p]
            if v[0] == 'const': return v[1]
            f = Bm.var(nets.index(repr(v[0]))); return Bm.NOT(f) if v[1] else f
        return I
    fa = cell_fn(Bm, ca, mk(la)); fb = cell_fn(Bm, cp or cb, mk(lb))
    if cp: return fa['sumout'] == fb['combout']
    return all(fa[o] == fb[o] for o in ob)
def asplain():
    """an adder cell of PROVEN whose carry nothing live reads can come back as a plain cell: its sum is then the plain output, under
    another net name (#4683: bit 0 of an adder whose other bits were unread). Such a net of READBACK is taken for the sum only if
    the plain output is the same function of the same nets as the sum was; its readers are then compared as any other. Cells in a
    row are found one after the other, each by inputs already compared"""
    done = set(); more = True
    while more:
        more = False
        for k, n in ia.items():
            if k[0] != LC or k in done or k not in ib: continue
            ca = A.cells[n]; cb = B.cells[ib[k]]; oa = set(ca['ports']) & set(LOUT)
            if 'sumout' not in oa or set(cb['ports']) & set(LOUT) != {'combout'}: continue
            if any(ca['ports'][o][0] in seen_ for o in oa - {'sumout'}): continue
            if not same_lc({**ca, 'ports': {p: v for p, v in ca['ports'].items() if p in ('sumout',) or p not in LOUT}},
                           {**cb, 'ports': {('sumout' if p == 'combout' else p): v for p, v in cb['ports'].items()}}, cb): continue
            db[B.res(cb['ports']['combout'][0])[0]] = (k[1], 'sumout', 0); done.add(k); more = True
    return done
PL = asplain()
st = collections.Counter(); bad = []
for k, n in ia.items():
    m = ib.get(k); ca = A.cells[n]
    if m is None:
        if ca['type'] in (LC, 'dffeas') and (n not in live or all(ca['ports'][o][0] in KC for o in OUTS[ca['type']] if o in ca['ports'])):
            st['tables without inputs that quartus_map put into their readers as a constant' if any(ca['ports'][o][0] in KN[id(A)] for o in OUTS[ca['type']] if o in ca['ports'])
               else 'removed by quartus_map: constant or unread in the proven netlist (%s)' % ca['type']] += 1
        else: bad.append(('missing after the read-back', n))
        continue
    cb = B.cells[m]
    if ca['type'] == 'dffeas':
        if par(ca) == par(cb) and regsig(ca, canonA) == regsig(cb, lambda x: canon(B, db, x)): st['dffeas'] += 1
        else: bad.append(('register differs', n))
        continue
    if ca['type'] == LC:
        if k in PL: st[LC + ' (an adder cell as a plain one: the carry unread, the same sum)'] += 1
        elif same_lc(ca, cb): st[LC + ' (same functions of the same nets)'] += 1
        else: bad.append(('logic cell differs', n))
        continue
    if par(ca) != par(cb): bad.append(('parameters differ', n)); continue
    okc = True
    for p in set(ca['ports']) | set(cb['ports']):
        if p in OUTS.get(ca['type'], ()): continue
        sa = [canonA(x) for x in ca['ports'].get(p, ())]; sb = [canon(B, db, x) for x in cb['ports'].get(p, ())]
        if same(sa, sb, ca['type'], p, [canonA(x) for x in ca['ports'].get('clk', ())]): continue
        # a RAM block's second clock tied low in the proven netlist and left out by quartus_map: no register of the
        # block is on it (it would be a signal), so the port is unused either way
        if ca['type'] == 'cyclonev_ram_block' and p == 'clk1' and not sb and sa == [('const', 0)]: st['RAM blocks whose unused second clock, tied low, quartus_map leaves unconnected'] += 1; continue
        okc = False; bad.append(('input %s differs' % p, n)); break
    if okc: st[ca['type']] += 1
for (ty, p), k in sorted(TIE.items()): st['%s %s positions the atom does not use, tied off by quartus_map' % (ty, p)] += k
for k, n in pa.items():
    m = pb.get(k)
    if m is None or A.cells[n]['params'] != B.cells[m]['params']: bad.append(('PLL atom differs or is missing', n)); continue
    # which shift-enable line of the reconfiguration block reaches which counter is picked anew by every synthesis run
    # (two normal compiles differ in it too) and settled by the fitter with the counters' places: not compared
    pa_ = {p: [canon(A, da, x) for x in ss] for p, ss in A.cells[n]['ports'].items() if p != 'shiften'}
    pb_ = {p: [canon(B, db, x) for x in ss] for p, ss in B.cells[m]['ports'].items() if p != 'shiften'}
    if pa_ != pb_: bad.append(('PLL atom connections differ: ' + ','.join(p for p in set(pa_) | set(pb_) if pa_.get(p) != pb_.get(p)), n)); continue
    st['PLL atoms, same parameters and connections'] += 1
if set(pb) - set(pa): bad.append(('extra PLL atoms', sorted(set(pb) - set(pa))[0]))
# nothing may exist only in the read-back. (An undriven pin reads back as it does in the normal flow, a plain
# "assign PIN = vcc": an open-drain buffer primitive on it would be a cell only in the read-back.)
for k, m in ib.items():
    if k not in ia: bad.append(('only in the read-back', m))
# pins tied to a constant by a plain assignment (constant pins and undriven pins): the same on both sides
ta = {a: v for a, v in A.alias.items() if v[0] in CONST and '|' not in a and '~' not in a}
tb = {a: v for a, v in B.alias.items() if v[0] in CONST and '|' not in a and '~' not in a}
if ta != tb: bad.append(('constant pins differ', sorted(a for a in set(ta) | set(tb) if ta.get(a) != tb.get(a))[:1]))
st['pins tied to a constant or left undriven, written the same way'] += len(ta)
# every pin or renamed net that is an alias of a net (plain or inverted): the same source, the same polarity
for a, v in A.alias.items():
    if '__ALT_INV__' in a or v[0] in CONST or A.res(a)[0] in CONST: continue
    b = a if a in B.alias or '|' not in a else g(a)
    if b not in B.alias and b not in db and not any(b == x for x in B.drv): bad.append(('alias missing after the read-back', a)); continue
    if canon(A, da, a) != canon(B, db, b): bad.append(('alias differs', a)); continue
    st['pins and renamed nets, same source and polarity'] += 1
print('  tables without inputs in the proven netlist: %d; constants folded in it: %d nets; registers stuck at 0 from power-up on (data input a constant 0): %d %s' % (NT, len(KC) - NT, len(STUCK), [x[-50:] for x in STUCK[:6]]))
for k, v in sorted(st.items()): print('  %6d %s' % (v, k))
for b in bad[:12]: print('  DIFFERS: %s: %s' % (b[0], str(b[1])[-110:]))
print('read-back check: %d differences  RESULT %s' % (len(bad), 'PASS' if not bad else 'FAIL'))
sys.exit(1 if bad else 0)
