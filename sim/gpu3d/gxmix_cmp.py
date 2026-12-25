#!/usr/bin/env python3
"""gxmix_cmp.py DIR SUM [SUM ...]: the engine's clocks a frame of each micro-mix (SUM: lines "mix_NAME RTL N ..." of two-frame
runs, less mix_setup's) against the DS's measured cycles to idle (DIR/mix_ds.txt, a cycle being two clocks)"""
import sys, re
ds = {l.split()[0]: int(l.split()[1]) for l in open(sys.argv[1] + '/mix_ds.txt')}
runs = []
for f in sys.argv[2:]:
    d = {}
    for l in open(f):
        m = re.match(r'mix_(\S+) RTL (\d+)', l)
        if m: d[m.group(1)] = int(m.group(2))
    runs.append({k: (v - d['setup']) / 2 for k, v in d.items()})
print(f'{"mix":24s} {"DS clocks":>10} ' + ' '.join(f'{f.split("/")[-1][:14]:>14} {"x DS":>5}' for f in sys.argv[2:]))
for k, v in ds.items():
    print(f'{k:24s} {2 * v:10d} ' + ' '.join(f'{r[k]:14.0f} {r[k] / (2 * v):5.2f}' if k in r else f'{"-":>14} {"":5}' for r in runs))
