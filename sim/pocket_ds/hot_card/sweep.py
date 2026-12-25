#!/usr/bin/env python3
"""sweep.py TAG...: tb_hot_card builds over the raster's speed, the Pocket's pace and random mixes of the DS's clients."""
import os, random, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
def run(tag, a):
    o = subprocess.run(['nice', '-n', '10', f'build/hot-card/{tag}/Vtb_hot_card'] + [f'+{k}={v}' for k, v in a.items()], capture_output=True, text=True).stdout
    m = re.search(r'fifo max (\d+)/64 lost (\d+) \| save bad (\d+) dry \d+ least ahead (-?\d+) \| of (\d+) words \| wait max ([\d.]+) us \| urgent ([\d.]+)% longest ([\d.]+) us .*capture line (\d+), bottom line (\d+) \(late (\d+)\) clk_sys \| capture lines not done in a line (\d+) of (\d+) .*cache reads (\d+) longest (\d+) clk_bus \| takes (\d+) (\d+) (\d+) (\d+) (\d+)', o)
    if not m or 'ERROR' in o: return None, o[-400:]
    return dict(zip(('max', 'lost', 'bad', 'least', 'words', 'wait', 'urg', 'hot', 'cap', 'bot', 'late', 'clate', 'clines', 'cn', 'cw', 't0', 't1', 't2', 't3', 't6'), map(float, m.groups()))), o
ex = ThreadPoolExecutor(int(os.environ.get('N') or 5))
tags = sys.argv[1:]
RATES = (1000, 1190, 1500, 2070)
if 'grid' in tags:
    tags.remove('grid')
    G = (270, 350, 450, 500, 550, 600, 800, 1200)
    for name, base in (('ring alone', {}), ('+ blocks, bottom screen', dict(blk=20, vw=1)), ('+ blocks, bottom screen, capture', dict(blk=20, vw=1, cap=1))):
        for tag in tags:
            for job in (0, 1):
                print(f'{tag} {"card words: lost (fullest)" if job == 0 else "save: wrong words (least ahead)"}; {name}; clocks a ring line {G}')
                for ns in RATES:
                    rs = list(ex.map(lambda g: run(tag, dict(job=job, ns=ns, lines=100, ring=g, ringat=12, **base)), G))
                    print(f'  {ns / 1000:.2f} us ' + ' '.join('ERR' if r[0] is None else f'{int(r[0]["lost"])}({int(r[0]["max"])})' if job == 0 else f'{int(r[0]["bad"])}({int(r[0]["least"])})' for r in rs), flush=True)
if 'mix' in tags:
    tags.remove('mix')
    random.seed(9)
    N = 150
    mixes = [dict(seed=i + 1, lines=45, ringat=random.choice([8, 11, 14]), ring=random.choice([0, 260, 300, 400, 700, 1500]), vw=random.choice([0, 1, 2]), cap=random.choice([0, 1]), capn=random.choice([3, 4, 8]),
                  post=random.choice([0, 0, 6, 9, 14]), scat=random.choice([0, 1, 2]), blk=random.choice([0, 1, 12, 20, 40]), p0=random.choice([0, 32, 64]), p6=random.choice([0, 32])) for i in range(N)]
    for ns in (1000, 1190):
        for tag in tags:
            s = []
            for job in (0, 1):
                rs = [r[0] for r in ex.map(lambda a: run(tag, dict(job=job, ns=ns, **a)), mixes)]
                e = sum(r is None for r in rs); rs = [r for r in rs if r]
                key = 'lost' if job == 0 else 'bad'
                s.append(f'{"card" if job == 0 else "save"}: {sum(r[key] > 0 for r in rs)} of {N} with wrong words, ' + (f'fullest {int(max(r["max"] for r in rs))}' if job == 0 else f'least ahead {int(min(r["least"] for r in rs))}')
                         + f', wait {max(r["wait"] for r in rs)} us, errors {e}')
            print(f'mix {ns / 1000:.2f} us {tag}: ' + '; '.join(s), flush=True)
