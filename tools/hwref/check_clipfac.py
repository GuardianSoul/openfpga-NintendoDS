#!/usr/bin/env python3
"""clipfac (sw/hwref/clipfac, plan-next §21): which clip interpolation model the captured texels match.

    tools/hwref/check_clipfac.py RESULTS_DIR      (clipfac.csv from the card, or from tools/hwref/run_melonds.sh)

Prints the cells each model explains (m_exact = melonDS's per-attribute division; m_<K><P> = one factor of P bits,
K = T/F/R from the outside vertex (product truncated / floored / rounded factor), t/f/r from the inside one), the
models that explain every drawn cell, and the cells no model explains. Models that agree on every cell (high P) are
reported as one group: 16-bit texcoords can't tell them apart.
"""
import csv, os, sys
rows = [r for r in csv.DictReader(open(os.path.join(sys.argv[1], 'clipfac.csv')))]
models = [k for k in rows[0] if k.startswith('m_')]
drawn = [r for r in rows if r['u_ds'] != '-1']
print(f'{len(rows)} cells, {len(drawn)} drawn')
hit = {m: sum(r['u_ds'] == r[m] for r in drawn) for m in models}
best = max(hit.values())
groups = {}
for m in models: groups.setdefault(tuple(r[m] for r in drawn), []).append(m)
for g in sorted(groups.values(), key=lambda g: -hit[g[0]])[:8]:
    print(f'{hit[g[0]]:4d}  {" ".join(x[2:] for x in g)}')
full = [m for m in models if hit[m] == len(drawn)]
print('explain every drawn cell:', ' '.join(m[2:] for m in full) or 'none')
if not full:
    top = [m for m in models if hit[m] == best]
    for r in drawn:
        if all(r['u_ds'] != r[m] for m in top):
            print('  unexplained by the best:', r['panel'], r['cell'], 'plane', r['plane'], 'a/b', r['a'], r['b'],
                  's_in', r['s_in'], 'delta', r['delta'], 'ds', r['u_ds'], 'exact', r['m_exact'])
