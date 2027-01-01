#!/usr/bin/env python3
"""The ARM7 a DS frame, of runs with +a7pace +a7snd=snd.txt (scenes.py --plus): a7_pace.py SCENE_DIR TAG [TAG...]; the sound writes of each against the first's"""
import re, sys
from pathlib import Path
D = Path(sys.argv[1]); W = {}
for t in sys.argv[2:]:
    x = (D / f'run-{t}.log').read_text(errors='replace'); r = x[x.index('import: released'):] if 'import: released' in x else x
    f = [tuple(map(int, m)) for m in re.findall(r'a7pace clk (\d+) halted (\d+) instructions (\d+) from main RAM (\d+) DMA in main RAM (\d+) late sound steps (\d+)', r)][3:]
    n = max(len(f), 1); h = [100 * a[1] / a[0] for a in f] or [0]
    s = [tuple(map(int, m)) for m in re.findall(r'g3d swaps: (\d+) at video frame (\d+)', r)]
    print(f'{D.name} {t}: {len(f)} frames; ARM7 halted {sum(h) / n:.1f} % (least {min(h):.1f}); instructions {sum(a[2] for a in f) / n:.0f} a frame, from main RAM {sum(a[3] for a in f) / n:.0f} '
          f'(most {max([a[3] for a in f] or [0])}); DMA words in main RAM {sum(a[4] for a in f) / n:.0f} (most {max([a[4] for a in f] or [0])}); late sound steps {sum(a[5] for a in f)}; 3D swaps {s[-1][0] - s[0][0] if s else "-"}')
    p = D / f'run-{t}' / 'snd.txt'
    W[t] = [(int(a), b) for a, b in (l.split(' ', 1) for l in p.read_text().splitlines())] if p.exists() else []
b = sys.argv[2]
for t in sys.argv[3:]:
    n = 0
    for x, y in zip(W[b], W[t]):
        if x[1] != y[1]: break
        n += 1
    d = sorted((y[0] - x[0]) / 67.03 for x, y in zip(W[b][:n], W[t][:n]))      # us
    print(f'  sound writes {b} {len(W[b])}, {t} {len(W[t])}: the first {n} the same' + (f', later by {d[n // 2]:.1f} us (median), {d[0]:.1f} to {d[-1]:.1f}' if n else ''))
