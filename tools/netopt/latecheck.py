#!/usr/bin/env python3
"""latecheck.py NEW.pkl [OLD.pkl] [timing_endpoints.log ...]: the delay estimate of late.py on a netlist. No proof and no
gate: it says where a fit may get slower, before the fit.
With OLD.pkl: the late registers of either netlist whose estimate got longer by 0.2 ns or more, by name.
With the endpoint slacks of placed fits (timing_endpoints.log, which build_ds.sh leaves with every fit): how many of the
registers with little slack in one of them the estimate finds (Late.fixed), which is how its limit was set."""
import sys, os, re, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL
from late import Late
def slacks(files):
    """{register output: the least slack in any of the files}; a register the fitter doubled counts as one"""
    S = {}
    for f in files:
        for l in open(f, errors='replace'):
            c = [x.strip() for x in l.split(';')[1:-1]]
            if len(c) >= 3 and re.match(r'^-?\d+\.\d+$', c[0]):
                t = c[2].replace('~DUPLICATE', ''); S[t] = min(float(c[0]), S.get(t, 99.0))
    return S
def group(q): return re.sub(r'\[\d+\]|~\w+$', '', q.split('|')[-1]), q.split('|')[-2][-30:] if '|' in q else ''
def main(argv):
    pk = [a for a in argv if a.endswith('.pkl')]; S = slacks([a for a in argv if not a.endswith('.pkl')])
    B = Late(NL(pk[0])); q = lambda n: B.N.cells[n]['ports']['q'][0]
    for ck, k in collections.Counter(B.ck.values()).most_common(6):
        r = [n for n in B.ck if B.ck[n] == ck]
        print('%-44s%s %6d registers, limit %5.2f ns, longest %5.2f; late %5d, fed from another clock %5d, fixed %5d' % (ck[0][-44:], '~' if ck[1] else ' ', k, B.limit[ck],
              max(B.need[n] for n in r), sum(B.need[n] > B.limit[ck] for n in r), sum(B.foreign(n) for n in r), sum(B.fixed(n) for n in r)))
    if S:
        at = {q(n): n for n in B.ck}
        for lim in (0.0, .3, .6, 1.0, 1.5):
            hot = [at[t] for t, v in S.items() if v < lim and t in at]; fx = sum(B.fixed(n) for n in hot)
            print('slack under %.1f ns in one of the fits: %5d registers, %5d of them fixed (%.1f %%)' % (lim, len(hot), fx, 100 * fx / max(1, len(hot))))
    if len(pk) < 2: return
    A = Late(NL(pk[1])); g = collections.defaultdict(list); n = m = 0; up = dn = 0.0
    for r in sorted(set(A.need) & set(B.need)):
        x, y = A.need[r], B.need[r]
        if max(x, y) <= A.limit[A.ck[r]]: continue
        n += 1; up += max(0.0, y - x); dn += max(0.0, x - y)
        if y - x >= .2: b = B.pins(r); m += 1; g[group(q(r))].append((y - x, x, y, max(b, key=b.get), S.get(q(r))))
    for k, v in sorted(g.items(), key=lambda kv: -max(kv[1])[0]):
        w = max(v); s = [x[4] for x in v if x[4] is not None]
        print('  %4d registers, %4.1f -> %4.1f ns at %-6s  %s %s%s' % (len(v), w[1], w[2], w[3], k[1], k[0], ', least slack in a fit %.3f' % min(s) if s else ''))
    w = max((v for x in g.values() for v in x), default=None)
    print('delay estimate of the %d late registers: %d later by 0.2 ns or more%s; the changes add up to %.0f ns later and %.0f ns earlier' % (n, m, ' (at most %.1f)' % w[0] if w else '', up, dn))
if __name__ == '__main__': main(sys.argv[1:])
