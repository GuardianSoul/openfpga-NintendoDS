#!/usr/bin/env python3
"""placedprice.py OLD.pkl FIT.rpt,... NEW.pkl FIT.rpt,... [STEP_IN.pkl STEP_OUT.pkl]: how much of a change's price the placed fits show.

OLD.pkl and NEW.pkl are two netlists (vqm.py), each with the fit reports (apf_top.fit.rpt) of its placements. One total says little: one netlist's "ALMs
needed" differs by up to 440 between two seeds. But the change is not the same everywhere. For each entity of 25 ALMs or more (smaller ones count with the
one above) this takes the change of the ALMs the fitter says it needs (without those used as memory, the mean over the fits) and the change of the cells'
price, and fits a line: slope 1 means all of the price came back. The entity's size is a second term, since a fuller or emptier chip packs every one of them
tighter or looser. With STEP_IN and STEP_OUT, the netlists before and after one step of NEW's making, that step gets a slope of its own.
Three price lists: `halves` (cells of n inputs as placed fits had them), `quartus` (the estimate after synthesis), `whole` (half an ALM, or one from six inputs)."""
import sys, os, re, math, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, CONST
PRICE = {'halves': [0, .47, .49, .51, .53, .60, .97, 1.14], 'quartus': [0, .455, .455, .455, .455, .455, .776, 1.0], 'whole': [0, .5, .5, .5, .5, .5, 1, 1]}
DIN = ('dataa', 'datab', 'datac', 'datad', 'datae', 'dataf', 'datag'); LEAST = 25
def report(f):
    """{entity: (its own ALMs needed, of those used as memory)}, the chip's total"""
    out = {}; on = False; total = 0.0
    for l in open(f, errors='replace'):
        if 'Fitter Resource Utilization by Entity' in l and l.startswith(';'): on = True; continue
        if on and out and not l.strip(): break
        if not on or not l.startswith('; '): continue
        c = [x.strip() for x in l.rstrip('\n').strip(';').split(' ; ')]; full = next((x for x in c if x.startswith('|apf_top')), None)
        if full is None: continue
        own = lambda s: float(re.search(r'\(([\d.]+)\)', s)[1]) if '(' in s else 0.0
        out[full[1:]] = own(c[1]), own(c[5])
        if full == '|apf_top': total = float(re.match(r'[\d.]+', c[1])[0])
    return out, total
def entity(n):
    p = n.split('|'); i = max([k for k, x in enumerate(p[:-1]) if re.match(r'^[\w$\\]+:', x)] or [-1]); return 'apf_top' + ''.join('|' + x for x in p[:i + 1])
def cells(f):
    """{entity: how many carry cells ('arith') and logic cells of 0 to 7 inputs it has}"""
    N = NL(f); T = collections.defaultdict(collections.Counter)
    for n, c in N.cells.items():
        if c['type'] != 'cyclonev_lcell_comb': continue
        P = c['ports']; T[entity(n)]['arith' if 'sumout' in P or 'cout' in P or 'cin' in P else len({N.res(P[p][0])[0] for p in DIN if p in P} - set(CONST))] += 1
    return T
def fold(d, keep, val):
    out = collections.Counter()
    for e, v in d.items():
        while e not in keep and '|' in e: e = e.rsplit('|', 1)[0]
        out[e] += val(v)
    return out
def line(X, y, w):
    """weighted least squares: (coefficients, their standard errors)"""
    n = len(X[0]); M = [[sum(wi * x[i] * x[j] for x, wi in zip(X, w)) for j in range(n)] + [sum(wi * x[i] * yi for x, yi, wi in zip(X, y, w))] + [float(i == j) for j in range(n)] for i in range(n)]
    for i in range(n):
        p = max(range(i, n), key=lambda r: abs(M[r][i])); M[i], M[p] = M[p], M[i]; q = M[i][i]; M[i] = [x / q for x in M[i]]
        for r in range(n):
            if r != i: q = M[r][i]; M[r] = [x - q * z for x, z in zip(M[r], M[i])]
    c = [M[i][n] for i in range(n)]; s = sum(wi * (yi - sum(a * b for a, b in zip(c, x))) ** 2 for x, yi, wi in zip(X, y, w)) / max(1, len(y) - n)
    return c, [math.sqrt(s * M[i][n + 1 + i]) for i in range(n)]
def main(a):
    old, new = cells(a[1]), cells(a[3]); fits = [[report(f) for f in x.split(',')] for x in (a[2], a[4])]; step = [cells(f) for f in a[5:7]]
    for name, x, r in ((a[1], a[2], fits[0]), (a[3], a[4], fits[1])): print('%s: needed %s' % (os.path.basename(name), ' '.join('%.0f' % t for _, t in r)))
    size = collections.Counter(); every = [r for x in fits for r, _ in x]
    for r in every:
        for e, (need, mem) in r.items(): size[e] += (need - mem) / len(every)
    keep = {e for e in size if size[e] >= LEAST} | {'apf_top'}; mean = lambda x: collections.Counter({e: sum(fold(r, keep, lambda v: v[0] - v[1])[e] for r, _ in x) / len(x) for e in keep}); po, pn = map(mean, fits)
    for k, P in PRICE.items():
        cost = lambda T: fold(T, keep, lambda v: .5 * v['arith'] + sum(P[i] * v[i] for i in range(8))); so, sn = cost(old), cost(new); K = collections.Counter()
        if step: kb, ka = map(cost, step); K = collections.Counter({e: ka[e] - kb[e] for e in keep})
        E = sorted(e for e in keep if po[e] > 0 and pn[e] > 0); c, s = line([[sn[e] - so[e] - K[e], po[e]] + ([K[e]] if step else []) for e in E], [pn[e] - po[e] for e in E], [1 / max(10.0, po[e]) for e in E])
        print('%-8s %d entities; price %.0f -> %.0f; placed %+.0f; slope %.2f+-%.2f, by size %+.4f+-%.4f%s' % (k, len(E), sum(so.values()), sum(sn.values()), sum(pn[e] - po[e] for e in E), c[0], s[0], c[1], s[1],
            '; the step (%+.0f): slope %.2f+-%.2f, so %+.0f' % (sum(K.values()), c[2], s[2], c[2] * sum(K.values())) if step else ''))
if __name__ == '__main__': main(sys.argv)
