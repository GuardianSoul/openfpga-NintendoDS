#!/usr/bin/env python3
"""whole.py: a save's write as a whole (tb.sv +job=2) under mix.py's 60 random mixes with service CPU and ROM hits: builds dry (-GSAVE_DRY=1),
nodry (-GSAVE_DRY=0) and drymut (-GSAVE_DRY=1 +define+SAVE_DRY_MUT) of build.sh. The traffic lasts 7.6 ms (8 ms: two writes), then stops; the last
group keeps it up for 127 ms: the writes must follow the slow turns (16 ms here, 65 s in the core)."""
import random, re, subprocess, collections
from concurrent.futures import ThreadPoolExecutor
random.seed(21); N = 60; R = lambda *a: random.choice(a)
mix = [dict(seed=i + 1, lines=120, ringat=R(8, 11, 14), ring=R(0, 1538, 2000, 3000), vw=R(0, 1, 2), cap=R(0, 1), capn=R(3, 4, 8), post=R(0, 0, 0, 9, 14), scat=R(0, 1), blk=R(0, 1, 12, 20, 40), p0=R(0, 32, 64), p6=R(0, 32)) for i in range(N)]
def run(tag, a):
    o = subprocess.run(['nice', '-n', '15', f'build/hot-card/{tag}/Vtb_hot_card'] + [f'+{k}={v}' for k, v in a.items()], capture_output=True, text=True).stdout
    m = re.search(r'writes (\d+), of them wrong (\d+) \| counted as written (\d+), wrong then (\d+) \| the file at the end: (\d+) words wrong \| too soon (\d+)', o)
    return None if not m or 'ERROR' in o else tuple(map(int, m.groups()))
ex = ThreadPoolExecutor(6); B = dict(job=2, serv=35, card=80, quiet=45000)
def group(name, tag, ms, **x):
    rs = list(ex.map(lambda a: run(tag, dict(a, **B, **x)), ms)); e = sum(r is None for r in rs); rs = [r for r in rs if r]
    print(f'{tag:6} {name:34}: {len(rs)} mixes, errors {e}; a write wrong in {sum(r[1] > 0 for r in rs)}; counted as written though wrong in {sum(r[3] > 0 for r in rs)}, wrong at the end in {sum(r[4] > 0 for r in rs)}, '
          f'never counted {sum(r[2] == 0 for r in rs)}; writes a save {dict(sorted(collections.Counter(r[0] for r in rs).items()))}; too soon {sum(r[5] for r in rs)}', flush=True)
    return rs
if __name__ == '__main__':
    r = group('1.00 us', 'dry', mix, ns=1000)
    bad = [m for m, q in zip(mix, r) if q[1] > 0]
    group('1.00 us, GBA slot', 'dry', bad[:10], ns=1000, gba=1)
    group('1.19 us', 'dry', mix, ns=1190)
    group('1.00 us, 127 ms of it', 'dry', [dict(m, lines=2000) for m in bad[:4]], ns=1000)
    group('1.00 us', 'nodry', mix[:30], ns=1000); group('1.00 us', 'drymut', mix[:30], ns=1000)
