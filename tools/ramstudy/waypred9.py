#!/usr/bin/env python3
"""ARM9 I-cache way prediction / serial tag-then-data on melonDS census arm9.trc (PC every 17 words).
Card I-cache: 16 KiB, 4-way, 32-byte lines (128 sets), per-set round-robin victim. Cached: main RAM 0x02xxxxxx and
BIOS9 0xFFFFxxxx (as icache9.py). A 'line access' is a fetch whose line differs from the previous fetch's (the core keeps
the current line's way). Cost per line access that hits:
  serial  : +1 clk always (tag read, then the one data way)
  mru     : +1 clk when the hit way != the set's MRU way (per-set 2-bit table, updated on every access)
  seq+mru : the next sequential line predicted as the current line's way if it hits there, else MRU
Misses cost nothing extra (the fill names the way)."""
import sys
import numpy as np
SETS, WAYS = 128, 4

def main():
    d, fr = sys.argv[1], int(sys.argv[2])
    rec = np.memmap(f'{d}/arm9.trc', dtype='<u4', mode='r')
    pc = np.array(rec[0::17], dtype=np.uint32)
    ninsn = len(pc)
    cached = ((pc >> 24) == 0x02) | (pc >= 0xFFFF0000)
    ln_all = pc >> 5
    # line accesses: any fetch whose line differs from the previous fetch (cached or not)
    chg = np.ones(ninsn, dtype=bool); chg[1:] = ln_all[1:] != ln_all[:-1]
    sel = chg & cached
    lines = ln_all[sel].tolist()
    seqf = np.zeros(ninsn, dtype=bool); seqf[1:] = ln_all[1:] == ln_all[:-1] + 1
    seq = seqf[sel].tolist()
    tag = [[-1] * WAYS for _ in range(SETS)]; rr = [0] * SETS; mru = [0] * SETS
    MEMO = (256, 512, 1024); memo = {m: [0] * m for m in MEMO}; mp_memo = {m: 0 for m in MEMO}
    hits = miss = mp_mru = mp_seq = 0; prev_way = 0
    for b, sq in zip(lines, seq):
        s = b % SETS; t = tag[s]
        if b in t:
            w = t.index(b); hits += 1
            if w != mru[s]: mp_mru += 1
            pred = prev_way if sq else mru[s]
            if w != pred: mp_seq += 1
            for m in MEMO:
                if memo[m][b % m] != w: mp_memo[m] += 1
        else:
            miss += 1
            try: w = t.index(-1)
            except ValueError: w = rr[s]; rr[s] = (rr[s] + 1) % WAYS
            t[w] = b
        mru[s] = w; prev_way = w
        for m in MEMO: memo[m][b % m] = w
    f = lambda x: x / fr
    B = 1.12e6
    print(f'insn/frame {f(ninsn):,.0f}  cached {cached.mean():.1%}  line accesses (cached) {f(len(lines)):,.0f}  '
          f'hits {f(hits):,.0f}  misses {f(miss):,.0f}')
    print(f'  serial   +{f(hits):9,.0f} clk/frame = {f(hits) / B:6.2%}')
    for name, n in [('mru128', mp_mru)] + [(f'memo{m}', mp_memo[m]) for m in MEMO]:
        print(f'  {name:8s} mispredict {n / max(hits,1):5.1%}: 1 clk {f(n) / B:6.2%}  2 clk {2 * f(n) / B:6.2%}  ({f(n):,.0f}/frame)')

if __name__ == '__main__':
    main()
