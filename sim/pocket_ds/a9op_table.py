#!/usr/bin/env python3
"""ARM9 clocks per frame by operation, the core's against the DS model's, from a +a9op log (a9op_prof.svh).
   a9op_table.py LOG [FIRST LAST]    frames FIRST..LAST averaged (default: the last two whole frames)
"stall": clocks the M stage or the fetch waited; "behind DMA": of them, while an ARM9 DMA is busy (the DS model has no DMA). Logs made before 2026-12-22 06:00 counted only the
clocks of a transfer and not the gaps between them, too few in a DMA-heavy scene. Take whole frames after the state's release."""
import re, sys
NAMES = ['main RAM load, cached', 'main RAM store, cached', 'main RAM load, uncached', 'main RAM store, uncached', 'VRAM load', 'VRAM store',
         'I/O load', 'I/O store', 'geometry port', 'palette/OAM load', 'palette/OAM store', 'TCM', 'other (BIOS, slot 2)', 'cache operations',
         'instruction line', 'uncached fetch']
rows, tot = {}, {}
for l in open(sys.argv[1], errors='replace'):
    m = re.match(r'a9opc frame (\d+) (.*)', l)
    if m: rows[int(m[1])] = {int(k): [int(x) for x in v.split('/')] for k, v in (p.split(':') for p in m[2].split())}
    m = re.match(r'a9op frame (\d+) run (\d+) halt (\d+) retired (\d+)', l)
    if m: tot[int(m[1])] = [int(m[i]) for i in (2, 3, 4)]
if not rows: sys.exit('no a9opc lines: was the run made with +a9op?')
fr = range(int(sys.argv[2]), int(sys.argv[3]) + 1) if len(sys.argv) > 3 else sorted(rows)[-2:]
n = len(fr); avg = lambda k, i: sum(rows[f].get(k, [0] * 5)[i] for f in fr) / n
print(f'frames {min(fr)}-{max(fr)}: run {sum(tot[f][0] for f in fr)//n:,}, halted {sum(tot[f][1] for f in fr)//n:,}, retired {sum(tot[f][2] for f in fr)//n:,}\n')
print('| operation | accesses | stall, core | behind DMA | DS model | core − DMA − DS |\n|---|---|---|---|---|---|')
out = []
for k in range(16):
    a = [avg(k, i) for i in range(5)]
    if a[0] or a[2]: out.append((a[2] - a[4] - a[3], k, a))
for d, k, a in sorted(out, reverse=True):
    print(f'| {NAMES[k]} | {a[0]:,.0f} | {a[2]:,.0f} | {a[4]:,.0f} | {a[3]:,.0f} | {d:+,.0f} |')
s = [sum(a[i] for _, _, a in out) for i in range(5)]
print(f'| total | | {s[2]:,.0f} | {s[4]:,.0f} | {s[3]:,.0f} | {s[2]-s[4]-s[3]:+,.0f} |')
