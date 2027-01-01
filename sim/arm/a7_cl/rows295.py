#!/usr/bin/env python3
"""ARM7 cycles an operation (a ring: a round) of the DS probe's loops: rows295.py DIR BUILD... beside the DS's (R295, docs/hwref-run39.md)"""
import re, sys
from pathlib import Path
O = Path(sys.argv[1]); B = sys.argv[2:]; N = (O / 'r295.names').read_text().split()
DS = [2.234375] * 3 + [2.34375] + [14.109375] * 3 + [14.21875] + [13.234375] * 3 + [16.84375] + [13.234375] * 3 + [20.34375] + [30, 43]
X = [{int(a): int(b) for a, b in re.findall(r'^MARK (\d+) (\d+)', (O / f'r295.{b}.txt').read_text(), re.M)} for b in B]
print(f'{"":10s}{"DS":>10s}' + ''.join(f'{b:>18s}' for b in B)); worst = [0] * len(B)
for i, n in enumerate(N):
    l = f'{n:10s}{DS[i]:10.4f}'
    for j, m in enumerate(X):
        t = [m[4 * i + 2 * k + 1] - m[4 * i + 2 * k] for k in (0, 1)]; v = (t[1] - t[0]) / 2 / 12 / 64
        e = 100 * (v / DS[i] - 1); worst[j] = max(worst[j], abs(e)); l += f'{v:10.4f} {e:+6.1f}%'
    print(l)
print('largest error', ' '.join(f'{b} {w:.1f}%' for b, w in zip(B, worst)))
