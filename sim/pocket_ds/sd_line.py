#!/usr/bin/env python3
"""The SDRAM budget from a run's +sdline rows (sim/pocket_ds/sd_line.svh): python3 sd_line.py RUN.log [--first F]

Per client: clk_mem a line, mean over the visible lines and over the frame, and in the busiest lines."""
import argparse
import re
from pathlib import Path

NAMES = ['bottom rd', 'bridge wr', 'VRAM rd', 'ROM', 'BIOS/fw', 'save', 'ring rd', 'bottom wr', 'ring wr', 'posted wr', 'overhead', 'free']


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('log')
    ap.add_argument('--first', type=int, default=0)
    ap.add_argument('--top', type=int, default=6, help='the busiest lines listed')
    a = ap.parse_args()
    rows = []
    for l in Path(a.log).read_text(errors='replace').splitlines():
        if not l.startswith('sdline '):
            continue
        n = [int(x) for x in re.findall(r'-?\d+', l[7:])]
        f, y, v, ref, b2, bt, full, pw, hu = n[0], n[1], n[2:14], n[14], n[15], n[16], n[17], n[18], n[19]
        if f >= a.first and sum(v) > 6000:
            rows.append((f, y, v, ref, b2, bt, full, pw, hu))
    if not rows:
        raise SystemExit('no sdline rows')
    vis = [r for r in rows if r[1] < 192]
    print(f'{len(rows)} lines, {len(vis)} visible; clk_mem a line')
    top = sorted(vis, key=lambda r: r[2][11])[:max(1, len(vis) // 100)]
    print(f'{"client":10s} {"frame":>7s} {"visible":>8s} {"busiest 1 %":>12s} {"max":>6s}')
    for i, nm in enumerate(NAMES):
        c = lambda rs: sum(r[2][i] for r in rs) / len(rs)
        print(f'{nm:10s} {c(rows):7.0f} {c(vis):8.0f} {c(top):12.0f} {max(r[2][i] for r in vis):6d}')
    for nm, k in (('2D blocks', 4), ('tex blocks', 5), ('FIFO full', 6), ('post wait', 7), ('2D hurry', 8)):
        c = lambda rs: sum(r[k] for r in rs) / len(rs)
        print(f'{nm:10s} {c(rows):7.0f} {c(vis):8.0f} {c(top):12.0f} {max(r[k] for r in vis):6d}')
    for lim in (0, 100, 500, 1000):
        print(f'visible lines with at most {lim} clk free: {sum(r[2][11] <= lim for r in vis) / len(vis):.1%}')
    print('busiest lines: frame line | ' + ' | '.join(NAMES))
    for r in top[:a.top]:
        print(f'{r[0]} {r[1]} | ' + ' | '.join(map(str, r[2])) + f' | blocks 2D {r[4]} tex {r[5]}, FIFO full {r[6]}, post wait {r[7]}, hurry {r[8]} clk_sys')


if __name__ == '__main__':
    main()
