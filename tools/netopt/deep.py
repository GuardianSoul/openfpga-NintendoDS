#!/usr/bin/env python3
"""deep.py RTL.pkl NET.pkl [MORE]: does a path of the finished netlist go through far more logic than any path of the RTL
synthesis? Then the route went wrong, and the build ends here, before a fit is spent on it.

NDSPlay082's first fit (#4505) missed by 22.8 ns: restore.py had written a carry chain of the divider as one table behind
the other, a path of 67 cells. Every step had proven its result, because the function was right; no step looked at the time.

The estimate is late.py's (the delays of placed fits), for every register and for every input of a memory or a DSP block. An end
fails when the netlist's estimate is
  - more than MORE ns (NETOPT_DEEP, 1.5) over both the same end's and the longest of any end of its clock after the RTL synthesis
    (that longest one has the paths that may take two clocks in it: 19.1 ns for clk_sys in NDSPlay082), or
  - more than twice MORE over the same end's after the RTL synthesis, and over three fifths of that longest one: a path of
    one clock that grew by a fifth of the clock.
The steps do move delay between ends: in NDSPlay082 before the repair the ends over 11 ns had grown by 2.1 ns at most, and the longest
of all had got 0.8 ns shorter. Exit 1 with the ends that fail, the worst first, and the cells on the worst one's path."""
import sys, os, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, LC, LOUT, CONST, OUTS
from late import Late
CLOCKS = ('clk', 'clk0', 'clk1', 'clrn', 'prn', 'aclr', 'clr', 'clr0', 'clr1')
def ends(L):
    """{(cell, port, index): (estimate, clock)} of every register (its latest input) and every block input behind logic"""
    N = L.N; E = {}
    for n, c in N.cells.items():
        t = c['type']; P = c['ports']
        if t == LC: continue
        if t == 'dffeas':
            if n in L.need: p = L.pins(n); E[(n, max(p, key=p.get) if p else 'd', 0)] = (L.need[n], L.ck[n])
            continue
        if t not in OUTS: continue
        ck = next((L.clock(P[p][0]) for p in ('clk0', 'clk') if p in P), ('?', False))
        for p, ss in P.items():
            if p in OUTS[t] or p in CLOCKS or p.startswith('clk'): continue
            for i, s in enumerate(ss):
                b = N.res(s)[0]
                if b in N.drv: E[(n, p, i)] = (L.of(b) + L.wire(b) + .3, ck)
    return E
def path(L, b):
    """the cells before net b, always the latest input"""
    N = L.N; out = []
    while b in N.drv:
        n = N.drv[b][0]; out.append((n, L.of(b))); ins = [N.res(s)[0] for p, ss in N.cells[n]['ports'].items() if p not in LOUT for s in ss]
        ins = [x for x in ins if x not in CONST]
        if not ins: break
        b = max(ins, key=lambda x: L.of(x) + L.wire(x))
    return out, b
def main(argv):
    MORE = float(argv[3] if len(argv) > 3 else os.environ.get('NETOPT_DEEP', '1.5'))
    A, B = Late(NL(argv[1])), Late(NL(argv[2])); a, b = ends(A), ends(B); top = collections.defaultdict(float); reg = {}
    for (n, p, i), (t, ck) in a.items():
        top[ck] = max(top[ck], t)
        if A.N.cells[n]['type'] == 'dffeas': reg[n] = t
    bad = []; grown = (0.0, 0.0, '-'); most = collections.defaultdict(lambda: (-99.0, None))
    for (n, p, i), (t, ck) in b.items():
        was = reg.get(n) if B.N.cells[n]['type'] == 'dffeas' else a.get((n, p, i), (None,))[0]
        over = t - max(was or 0.0, top.get(ck, 0.0)); long = was is not None and t > .6 * top.get(ck, 0.0)
        if over > most[ck][0]: most[ck] = (over, n)
        if long: grown = max(grown, (t - was, t, n[-90:]))
        if over > MORE or long and t - was > 2 * MORE: bad.append((t, was, ck, n, p, i))
    for ck, (over, n) in sorted(most.items(), key=lambda x: -top[x[0]]):
        if ck in top: print('  %-60s%s longest after the RTL synthesis %5.1f ns; the netlist\'s worst end %+5.1f against that' % (ck[0][-60:], '~' if ck[1] else ' ', top[ck], over))
    bad.sort(key=lambda x: (-x[0], x[3:]))
    for t, was, ck, n, p, i in bad[:12]: print('  TOO DEEP: %s %s[%d]: %.1f ns, %s after the RTL synthesis' % (n[-110:], p, i, t, 'new' if was is None else '%.1f' % was))
    if bad:
        t, was, ck, n, p, i = bad[0]; w, s = path(B, B.N.res(B.N.cells[n]['ports'][p][i])[0])
        print('  the path, from %s:' % s[-100:])
        for c, at in reversed(w): print('    %6.1f  %s' % (at, c[-110:]))
    print('  the long end that grew most: by %.1f ns to %.1f: %s' % grown)
    print('deep: %d ends of paths, %d of them far longer than after the RTL synthesis%s; the longest %+.1f ns against that synthesis\'s longest, the most a long one grew %.1f ns  RESULT %s' % (
        len(b), len(bad), ', the worst %.1f ns through %d cells' % (bad[0][0], len(path(B, B.N.res(B.N.cells[bad[0][3]]['ports'][bad[0][4]][bad[0][5]])[0])[0])) if bad else '', max(t for t, ck in b.values()) - max(t for t, ck in a.values()), grown[0], 'FAIL' if bad else 'PASS'))
    return 1 if bad else 0
if __name__ == '__main__': sys.exit(main(sys.argv))
