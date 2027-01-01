#!/usr/bin/env python3
"""sw/tests/dmads2 in the whole core beside the DS's own numbers (dstrip2.nds, 2026-12-31).
  sim/pocket_ds/dmads2.py DSDIR LOG...    DSDIR: the copied /hwref/dstrip2; LOG: a run's output with --wwatch 23e0000 (sim/pocket_ds/dmads2.sh)
Times are DS system cycles. A star: more than 5 % (and more than 2 cycles) from the DS."""
import collections, csv, re, sys
from pathlib import Path
ds = Path(sys.argv[1]); logs = sys.argv[2:]
MODE = ['up', 'down', 'fixed']; TO = ['vram', 'palette', 'oam']; RT = ['main vram', 'vram palette', 'main main', 'vram main', 'main palette', 'io vram', 'io main']; TN = ['main', 'wram', 'vram']


def rows(n): return [r for r in csv.reader((ds / n).read_text().splitlines()[2:])]


def read(p):
    out, tag = {}, None
    for l in open(p, errors='replace'):
        m = re.search(r'WW fabric\s+(\w+) <= (\w+)', l)
        if not m: continue
        a, v = int(m[1], 16) & 0x3F, int(m[2], 16)
        if a == 0: tag = v
        elif a == 16 and tag is not None: out[tag] = v; tag = None
    return out


runs = [(Path(p).stem, read(p)) for p in logs]
print('runs:', ', '.join(f'{n} ({len(d)} values)' for n, d in runs))
def star(v, d): return '*' if abs(v - d) > max(2, 0.05 * d) else ' '

d = {}
for f, t, s, g, b, n, c, w in rows('d2_dir.csv'): d[f, t, g if f != 'main' else s, int(b), int(n)] = int(c)
print('\n1. One DMA, N units: cycles from its start to the end seen by the ARM9 (DS | each run), and a unit between 64 and 256')
for k in range(15):
    f, t = ('main', TO[k // 3]) if k < 9 else (('vram', 'io')[(k - 9) // 3], 'main')
    for w, b in ((0, 32), (1, 16)):
        key = lambda n: d[f, t, MODE[k % 3], b, n]
        s = f'{f:5}{t:8}{MODE[k % 3]:6}{b} |' + ' '.join(f'{key(n):5}' for n in (1, 2, 4, 16, 64, 256)) + f' {(key(256) - key(64)) / 192:6.2f} |'
        for _, o in runs:
            v = {n: o.get(1 << 28 | k << 16 | w << 15 | n) for n in (1, 2, 4, 16, 64, 256)}
            if None in v.values(): s += ' (no data) |'; continue
            bad = sum(x >> 24 for x in v.values()); v = {n: x & 0xFFFFFF for n, x in v.items()}
            u, du = (v[256] - v[64]) / 192, (key(256) - key(64)) / 192
            s += ' '.join(f'{v[n]:5}{star(v[n], key(n))}' for n in v) + f' {u:6.2f}{"*" if abs(u / du - 1) > .05 else " "}' + (f' WRONG {bad}' if bad else '') + ' |'
        print(s)

print('\n2. CNT written at a cycle of the line: (words at the target), the timer read behind the store')
c = collections.defaultdict(set)
def words(x): return '0' if x == 0xFFFFFFFF else str((x & 0xFFFF) + 1) if x >> 24 == 0x5A and x & 0xFFFF < 256 else f'{x:08x}'
for t, v, k, _, ok, a, b, ln, cnt, w in rows('d2_cnt.csv'): c[t, int(v), int(k)].add((w, int(b)))
for v in (0, 1):
    for ti, t in enumerate(TN):
        print(f'{t}, ' + ('CNT = 0' if v == 0 else 'stop, the count stays'))
        for k in sorted({g & 0xFFF for _, o in runs for g in o if g >> 28 == 2 and g >> 24 & 15 == v and g >> 20 & 15 == ti}):
            e = c.get((t, v, k)); s = f'  {k:5}  DS ' + (f"{'/'.join(sorted({w for w, _ in e})):>5} {min(b for _, b in e):5}" if e else '    -     -')
            for _, o in runs:
                g = 2 << 28 | v << 24 | ti << 20 | k
                s += f"  | {words(o[g | 1 << 16]):>8} {o[g]:5}" if g | 1 << 16 in o and g in o else '  |        -     -'
            print(s)

print("\n3. Two channels at one VBlank: channel 1's first read, later than without channel 0 (its N units); the stamps' own spacing")
q = collections.defaultdict(list)
for f, t, n, o, r, ok, *x in rows('d2_route.csv'): q[f + ' ' + t, o, int(n)].append([int(i) for i in x])
s16 = lambda x: (x & 0xFFFF ^ 0x8000) - 0x8000
for o in (0, 1):
    for k, r in enumerate(RT):
        a = {n: [sum(z) / len(z) for z in zip(*q[r, ('vram', 'main')[o], n])] for n in (0, 1, 2, 4, 16)}
        line = f'{r:13} stamps to {("vram", "main")[o]} | DS alone at {a[0][0]:5.1f}, spacing {(a[0][3] - a[0][0]) / 3:4.2f}; ' + ' '.join(f'{a[n][0] - a[0][0]:6.1f}' for n in (1, 2, 4, 16)) + ' |'
        got = False
        for _, z in runs:
            m = {n: [z.get(3 << 28 | o << 24 | k << 20 | i << 16 | n) for i in range(4)] for n in (0, 1, 2, 4, 16)}
            if any(x is None for y in m.values() for x in y): line += ' (no data) |'; continue
            got = True; m = {n: [s16(x) for x in y] for n, y in m.items()}
            line += f' alone at {m[0][0]:4}, {(m[0][3] - m[0][0]) / 3:4.2f}; ' + ' '.join(f'{m[n][0] - m[0][0]:4}{star(m[n][0] - m[0][0], a[n][0] - a[0][0])}' for n in (1, 2, 4, 16)) + ' |'
        if got: print(line)
