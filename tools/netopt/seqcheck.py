#!/usr/bin/env python3
"""seqcheck.py OLD.pkl NEW.pkl: is NEW the netlist OLD with registers removed that are 0 from power-up on?
  1. NEW has every cell of OLD but a set R of registers; every cell has the same type and parameters, and every
     input reads the same net with the same polarity as in OLD, or the constant 0 (1 when inverted) where OLD reads
     a register of R. Pins and renamed nets are the same; none is a register of R.
  2. Every register of R powers up low and has no preset or asynchronous load.
  3. Induction: with the outputs of R at 0, the next value of every register of R, ena ? (sclr ? 0 : sload ? asdata
     : d) : q, is the constant 0 as a function of every other register, RAM, DSP and pin value (BDDs, to the leaves).
So R is 0 at power-up and stays 0 over any clock edge and any inputs, and NEW computes at every register, memory
and pin what OLD computes, from power-up on. (Not in every state: a state with a register of R at 1 is one OLD can
be put in on paper, and never reaches.) Exit 1 unless all three hold."""
import sys, os, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, BDD, Over, cell_fn, OUTS, CONST, LOUT
t0 = time.time(); A = NL(sys.argv[1]); B_ = NL(sys.argv[2]); bad = []
R = sorted(n for n in A.cells if n not in B_.cells)
extra = [n for n in B_.cells if n not in A.cells]
if extra: bad.append('cells only in NEW: %d (%s)' % (len(extra), extra[0]))
if any(A.cells[n]['type'] != 'dffeas' for n in R): bad.append('a removed cell is not a register')
R = [n for n in R if A.cells[n]['type'] == 'dffeas']
qR = set(A.cells[n]['ports']['q'][0] for n in R)
def cval(N, s):
    b, inv = N.res(s)
    return (CONST[b] ^ (1 if inv else 0)) if b in CONST else None
n1 = 0
for n, cb in B_.cells.items():
    ca = A.cells.get(n)
    if ca is None: continue
    if ca['type'] != cb['type'] or ca['params'] != cb['params'] or set(ca['ports']) != set(cb['ports']): bad.append('cell differs: ' + n); continue
    for p, sa in ca['ports'].items():
        sb = cb['ports'][p]
        if len(sa) != len(sb): bad.append('port width differs: %s.%s' % (n, p)); continue
        if p in OUTS.get(ca['type'], ()):
            if sa != sb: bad.append('output net differs: %s.%s' % (n, p))
            continue
        for x, y in zip(sa, sb):
            xb, xi = A.res(x)
            if xb in qR:
                if cval(B_, y) != (1 if xi else 0): bad.append('an input that read a removed register is not tied to its value: %s.%s' % (n, p))
                n1 += 1
            elif cval(A, x) is not None:
                if cval(B_, y) != cval(A, x): bad.append('constant input differs: %s.%s' % (n, p))
            elif B_.res(y) != (xb, xi): bad.append('input differs: %s.%s' % (n, p))
pa = {a: A.res(a) for a in A.alias if '__ALT_INV__' not in a}; pb = {a: B_.res(a) for a in B_.alias if '__ALT_INV__' not in a}
for a, v in pa.items():
    if v[0] in qR: bad.append('a pin or renamed net reads a removed register: ' + a)
    elif a not in pb or (pb[a] != v and not (v[0] in CONST and pb[a][0] in CONST and cval(A, a) == cval(B_, a))): bad.append('alias differs: ' + a)
if set(pb) - set(pa): bad.append('aliases only in NEW')
print('1. structure: %d registers removed, %d inputs tied to their value, %d differences' % (len(R), n1, len(bad)))
k2 = len(bad)
for n in R:
    c = A.cells[n]
    if c['params'].get('power_up', 'low') != 'low' or any(p in c['ports'] for p in ('prn', 'aload')) or 'd' not in c['ports']:
        bad.append('not a register that powers up low without preset: ' + n)
print('2. power-up: %d differences' % (len(bad) - k2))
# 3. induction, on OLD with the outputs of R at 0
k3 = len(bad); Bm = BDD(4000000); fn = {}; nv = [0]
def base(b0):
    st = [b0]
    while st:
        b = st[-1]
        if b in fn: st.pop(); continue
        if b in CONST: fn[b] = CONST[b]; st.pop(); continue
        if b in qR: fn[b] = 0; st.pop(); continue
        d = A.drv.get(b)
        if d is None: fn[b] = Bm.var(nv[0]); nv[0] += 1; st.pop(); continue
        cc = A.cells[d[0]]; need = [A.res(ss[0])[0] for p, ss in cc['ports'].items() if p not in LOUT and A.res(ss[0])[0] not in fn]
        if need: st.extend(need); continue
        def I(p):
            if p not in cc['ports']: return None
            bb, ii = A.res(cc['ports'][p][0]); f = fn[bb]
            return Bm.NOT(f) if ii else f
        for o, f in cell_fn(Bm, cc, I).items(): fn[cc['ports'][o][0]] = f
        st.pop()
    return fn[b0]
def sg(s):
    b, i = A.res(s); f = base(b)
    return Bm.NOT(f) if i else f
try:
    for n in R:
        P = A.cells[n]['ports']; ns = sg(P['d'][0])
        if 'sload' in P: ns = Bm.ite(sg(P['sload'][0]), sg(P['asdata'][0]) if 'asdata' in P else 0, ns)
        if 'sclr' in P: ns = Bm.AND(Bm.NOT(sg(P['sclr'][0])), ns)
        if 'ena' in P: ns = Bm.ite(sg(P['ena'][0]), ns, 0)          # holding: its own output, which is 0
        if ns != 0: bad.append('the next value can be 1 while all of R is 0: ' + n)
except Over: bad.append('induction: over the BDD limit')
print('3. induction: %d registers, %d free nets, %d differences' % (len(R), nv[0], len(bad) - k3))
for b in bad[:20]: print('   ', b)
print('%.0fs RESULT %s' % (time.time() - t0, 'PASS' if not bad else 'FAIL'))
sys.exit(0 if not bad else 1)
