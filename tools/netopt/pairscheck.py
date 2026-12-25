#!/usr/bin/env python3
"""pairscheck.py NETLIST.pkl PAIRS.pkl [WORKERS]: prove that the listed pairs of register outputs are never 1 together
from power-up on, independently of pairs.py (which found them). For every pair (a, b):
  base   a and b are outputs of registers that power up low, have no preset and no asynchronous load, and share one
         clock net and clock polarity. So both are 0 at power-up, and an asynchronous clear only makes one of them 0.
  step   with next(r) = ena ? (sclr ? 0 : sload ? asdata : d) : r built as a BDD over the register outputs and free
         nets (RAM, DSP and pin values) the logic below reads, next(a) and next(b) is 0 wherever every listed pair
         among those register outputs of the same clock holds. Registers of other clocks stay free.
Base and step for every pair make the list an inductive invariant of the netlist. A BDD over the limit fails the
check. Exit 0 and RESULT PASS only if every pair is proven."""
import sys, os, pickle, collections, time, multiprocessing
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, BDD, Over, cell_fn, LOUT, CONST
sys.setrecursionlimit(100000)
N = NL(sys.argv[1]); PAIRS = [tuple(p) for p in pickle.load(open(sys.argv[2], 'rb'))]; K = int(sys.argv[3]) if len(sys.argv) > 3 else 4
t0 = time.time(); reg = {c['ports']['q'][0]: n for n, c in N.cells.items() if c['type'] == 'dffeas'}; bad = []
def ok_reg(q):
    n = reg.get(q)
    if n is None: return False
    c = N.cells[n]
    return 'd' in c['ports'] and 'clk' in c['ports'] and 'prn' not in c['ports'] and 'aload' not in c['ports'] and c['params'].get('power_up', 'low') == 'low'
def clock(q): return N.res(N.cells[reg[q]]['ports']['clk'][0])
for a, b in PAIRS:
    if a == b or not ok_reg(a) or not ok_reg(b) or clock(a) != clock(b): bad.append((a, b))
print('pairs %d; base: %d do not qualify' % (len(PAIRS), len(bad)))
for p in bad[:10]: print('    %s / %s' % (p[0][-60:], p[1][-60:]))
if bad: print('%.0fs RESULT FAIL' % (time.time() - t0)); sys.exit(1)
WITH = collections.defaultdict(set)
for a, b in PAIRS: WITH[a].add(b); WITH[b].add(a)
def step(i):
    out = []
    for a, b in PAIRS[i::K]:
        B = BDD(2000000); f_of = {}; var_of = {}
        def net(x):
            todo = [x]
            while todo:
                y = todo[-1]
                if y in f_of: todo.pop(); continue
                if y in CONST: f_of[y] = CONST[y]; todo.pop(); continue
                d = N.drv.get(y)
                if d is None: var_of[y] = len(var_of); f_of[y] = B.var(var_of[y]); todo.pop(); continue
                c = N.cells[d[0]]; miss = [N.res(ss[0])[0] for p, ss in c['ports'].items() if p not in LOUT and N.res(ss[0])[0] not in f_of]
                if miss: todo.extend(miss); continue
                def I(p):
                    if p not in c['ports']: return None
                    z, inv = N.res(c['ports'][p][0]); return B.NOT(f_of[z]) if inv else f_of[z]
                for o, f in cell_fn(B, c, I).items(): f_of[c['ports'][o][0]] = f
                todo.pop()
            return f_of[x]
        def sig(s):
            z, inv = N.res(s); f = net(z)
            return B.NOT(f) if inv else f
        def nxt(q):
            P = N.cells[reg[q]]['ports']; f = sig(P['d'][0])
            if 'sload' in P: f = B.ite(sig(P['sload'][0]), sig(P['asdata'][0]) if 'asdata' in P else 0, f)
            if 'sclr' in P: f = B.AND(B.NOT(sig(P['sclr'][0])), f)
            if 'ena' in P: f = B.ite(sig(P['ena'][0]), f, net(q))
            return f
        try:
            f = B.AND(nxt(a), nxt(b)); ck = clock(a)
            same = sorted(q for q in var_of if q in reg and 'clk' in N.cells[reg[q]]['ports'] and clock(q) == ck)
            for q in same:
                if f == 0: break
                for r in sorted(WITH.get(q, ())):
                    if q < r and r in var_of and f != 0: f = B.AND(f, B.NOT(B.AND(B.var(var_of[q]), B.var(var_of[r]))))
            if f != 0: out.append((a, b, 'both can be 1'))
        except (Over, RecursionError): out.append((a, b, 'over the limit'))
        B.free()
    return out
with multiprocessing.get_context('fork').Pool(K) as pool: res = [x for r in pool.map(step, range(K)) for x in r]
print('step: %d of %d pairs not proven' % (len(res), len(PAIRS)))
for a, b, why in sorted(res)[:20]: print('    %s: %s / %s' % (why, a[-60:], b[-60:]))
print('%.0fs RESULT %s' % (time.time() - t0, 'PASS' if not res else 'FAIL'))
sys.exit(0 if not res else 1)
