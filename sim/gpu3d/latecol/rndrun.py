#!/usr/bin/env python3
"""rndrun.py FIRST LAST TSV BENCH...: rnd.py's seeds on one or more benches, one run at a time; TSV: seed, bench, verdict, clocks, the bench's line"""
import os, re, subprocess, sys
a, z, tsv, benches = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3], sys.argv[4:]; here = os.path.dirname(os.path.abspath(__file__)); n = {b: [0, 0] for b in benches}
done = {tuple(l.split('\t')[:2]) for l in open(tsv)} if os.path.exists(tsv) else set()
for s in range(a, z + 1):
    f = f'{tsv}.{s}.bin'
    for b in benches:
        if (str(s), b) in done: continue
        if not os.path.exists(f): subprocess.run([sys.executable, here + '/rnd.py', str(s), f], check=True)
        r = subprocess.run(['nice', '-n', '10', b, '+verilator+error+limit+1000000', '--trace', f, '--frames', '3'], capture_output=True, text=True, errors='replace'); o = r.stdout + r.stderr
        m = re.search(r'(\d+) frames, .* (\d+) differ; RTL (\d+) cycles', o); err = o.count('%Error'); ok = bool(m) and m[1] == '3' and m[2] == '0' and not err and not r.returncode
        n[b][not ok] += 1
        with open(tsv, 'a') as t: t.write(f"{s}\t{b}\t{'ok' if ok else 'BAD'}\t{m[3] if m else '-'}\t{m[2] if m else 'no result'} differ, {err} errors, exit {r.returncode}\n")
    if os.path.exists(f): os.remove(f)
for b in benches: print(f'{b}: {n[b][0]} seeds ok, {n[b][1]} BAD')
sys.exit(any(v[1] for v in n.values()))
