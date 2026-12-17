#!/usr/bin/env python3
"""plan-next 19: per-option benefit across census scenes from run_scene.sh output (results.txt).

Per-miss costs (clk_sys): texture/palette block 21 (rc11-carsel: 654K clk / 31.1K misses, the card's overlap),
ARM9 I-line fill 30 [E], ARM7 SRAM line 26 (R187, a7cache_model). A frame is 1,117,170 clk_sys.
"""
import re, sys, collections
FRAME = 1117170; CT, CP, CI = 21, 21, 30
sc = collections.OrderedDict(); cur = None
for l in open(sys.argv[1]):
    m = re.match(r'== (\S+) \((\S+),', l)
    if m:
        cur = sc.setdefault(m.group(1), {'game': m.group(2)[:-4]}); continue
    if cur is None: continue
    m = re.match(r'rendered frames (\d+).*VRAMCNT flushes (\d+)', l)
    if m: cur['rf'] = int(m.group(1)); cur['fl'] = int(m.group(2))
    m = re.match(r'(TEX|PAL) (\S+) .*misses/frame\s+([\d,]+)\s+worst band\s+([\d,]+)', l)
    if m: cur[m.group(1) + m.group(2)] = (int(m.group(3).replace(',', '')), int(m.group(4).replace(',', '')))
    m = re.match(r'(I\d+) 4w.*misses/frame\s+([\d,]+)', l)
    if m: cur[m.group(1)] = int(m.group(2).replace(',', ''))
    m = re.match(r'\S+: ([\d,]+) ARM7 instructions/frame', l)
    if m: cur['i7'] = int(m.group(1).replace(',', ''))
    m = re.match(r'([\d/:]+)\s+([\d,]+)\s+([\d,]+)\s+([\d.]+)%', l)
    if m: cur['A' + m.group(1)] = float(m.group(4))
def opt(name, f):
    vals = [(s, f(d)) for s, d in sc.items() if f(d) is not None]
    if not vals: return
    v = sorted(x for _, x in vals)
    games = collections.defaultdict(float)
    for s, x in vals: games[sc[s]['game']] = max(games[sc[s]['game']], x)
    worst = min(vals, key=lambda t: t[1])
    print(f'{name:34s} n={len(vals):3d} mean {sum(v)/len(v):6.2f}%  median {v[len(v)//2]:6.2f}%  max {v[-1]:6.2f}% '
          f'({max(vals, key=lambda t: t[1])[0]})  worst {worst[1]:6.2f}% ({worst[0]})  games>1%: {sum(1 for g in games.values() if g > 1)}/{len(games)}')
tx = lambda k: (lambda d: 100.0 * (d['TEXT16'][0] - d['TEX' + k][0]) * CT / FRAME if 'TEXT16' in d and d.get('rf') else None)
pl = lambda k: (lambda d: 100.0 * (d['PALP256'][0] - d['PAL' + k][0]) * CP / FRAME if 'PALP256' in d and d.get('rf') else None)
ic = lambda a, b: (lambda d: 100.0 * (d[a] - d[b]) * CI / FRAME if a in d and b in d else None)
a7 = lambda k: (lambda d: d['A512/1:256/1'] - d['A' + k] if 'A512/1:256/1' in d and 'A' + k in d else None)
print(f'{len(sc)} scenes, {len(set(d["game"] for d in sc.values()))} games; benefit as % of a frame (clk_sys saved / 1,117,170)')
for k in ('T24', 'T32', 'T64'): opt(f'texture 16 -> {k[1:]} KiB', tx(k))
for k in ('P384', 'P512'): opt(f'palette 256 -> {k[1:]} lines', pl(k))
opt('ARM9 I-cache 16 -> 8 KiB (cost)', ic('I16', 'I8'))
opt('ARM9 I-cache 16 -> 32 KiB', ic('I16', 'I32'))
for k in ('2048/1:1024/1', '4096/4:2048/4', '8192/4:4096/4'): opt(f'ARM7 {k}', a7(k))
if len(sys.argv) > 2:
    print('\nper scene: tex16 miss/fr, worst band, pal256, I8/I16 miss, ARM7 refused 512/256 -> 4K/2K')
    for s, d in sc.items():
        print(f"{s:26s} {d.get('TEXT16', (0, 0))[0]:7,d} {d.get('TEXT16', (0, 0))[1]:7,d} {d.get('PALP256', (0, 0))[0]:6,d} "
              f"{d.get('I8', 0):6,d}/{d.get('I16', 0):<6,d} {d.get('A512/1:256/1', 0):5.1f}% -> {d.get('A4096/4:2048/4', 0):5.1f}%  fl {d.get('fl', 0)}")


def risk():
    """late-line proxy: the worst 48-line band's texel + palette wait (misses x 21 clk) against the band's 48 x 4,248 clk;
    ARM7 busy: retired instructions x 1.5 CPI x 2 clk_sys + the refused share (R187 model)"""
    BAND = 48 * 4248
    tcfg = [('T16', 'P256'), ('T24', 'P384'), ('T32', 'P512'), ('T64', 'P512')]
    print('\n3D late-line proxy (texel + palette wait of the worst 48-line band / band time): scenes over 50 % | over 100 %')
    for t, p in tcfg:
        over50 = [s for s, d in sc.items() if 'TEX' + t in d and (d['TEX' + t][1] + d['PAL' + p][1]) * 21 > BAND / 2]
        over100 = [s for s, d in sc.items() if 'TEX' + t in d and (d['TEX' + t][1] + d['PAL' + p][1]) * 21 > BAND]
        print(f'  {t} + {p}: {len(over50):3d} | {len(over100):3d}   {", ".join(over100[:8])}')
    print('ARM7 busy estimate (share of a frame): scenes over 80 % | over 100 %')
    for k in ('512/1:256/1', '2048/1:1024/1', '4096/4:2048/4', '8192/4:4096/4'):
        b = {s: (d['i7'] * 1.5 * 2 / FRAME * 100 + d['A' + k]) for s, d in sc.items() if 'i7' in d and 'A' + k in d}
        o80 = [s for s, v in b.items() if v > 80]; o100 = [s for s, v in b.items() if v > 100]
        print(f'  {k:14s} {len(o80):3d} | {len(o100):3d}   max {max(b.values()):5.1f}% ({max(b, key=b.get)})  {", ".join(o80[:8])}')


risk()
