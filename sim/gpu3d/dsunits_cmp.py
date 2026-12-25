#!/usr/bin/env python3
"""dsunits_cmp.py CASES SUM[=NAME] ... [--ds CSV]: the dsunits geometry lists (dsunits_gen.sh) on tb_geom, the engine's system cycles a body:
the clocks of two frames of n2 bodies less two of n1, over 2 (frames) x 2 (clocks a cycle) x (n2 - n1). --ds: the DS run's dsunits_gx.csv
(its `last` column, the time to the last polygon; `busy` where the list makes none), and each engine's ratio to it.
A SUM line's `last N` (tb_geom's clocks to each frame's last polygon) is taken where the list makes polygons, as the DS's was measured; without it
the whole run counts, the swap's sort with it (about 2 cycles a polygon too many)."""
import csv, re, sys
a = sys.argv[1:]; ds = {}
if '--ds' in a:
    i = a.index('--ds')
    for r in csv.DictReader(open(a[i + 1])):
        if r['timeout'] == '0': ds[r['case']] = int(r['last_x100'] if int(r['polys2']) > int(r['polys1']) else r['busy_x100']) / 100
    del a[i:i + 2]
cases = [(n, int(x), int(y)) for n, x, y in (l.split() for l in open(a[0]))]
runs = []
for f in a[1:]:
    f, _, name = f.partition('='); d = {}
    for l in open(f):
        m = re.match(r'(\S+)_([ab]) RTL (\d+) (.*)', l)
        k = re.search(r'last (\d+)', l)
        if m: d[m[1], m[2]] = int(k[1]) if k and int(k[1]) else int(m[3]); d[m[1], 'ok'] = d.get((m[1], 'ok'), True) and '0 differ 0err' in m[4]
    runs.append((name or f.split('/')[-1], d))
print(f'{"list":18s}{"DS":>8}' + ''.join(f'{n[:12]:>13}{"x DS":>6}' for n, _ in runs))
for n, x, y in cases:
    o = f'{n:18s}' + (f'{ds[n]:8.1f}' if n in ds else f'{"-":>8}')
    for _, d in runs:
        if (n, 'b') not in d or (n, 'a') not in d: o += f'{"-":>13}{"":6}'; continue
        c = (d[n, 'b'] - d[n, 'a']) / 4 / (y - x); o += f'{c:12.1f}{" " if d[n, "ok"] else "!"}' + (f'{c / ds[n]:6.2f}' if n in ds and ds[n] else ' ' * 6)
    print(o)
