#!/usr/bin/env python3
"""SDRAM bank mappings against a run's access order (+sdtrace, sim/pocket_ds/sd_line.svh): row changes and the clocks
they cost, per mapping. The order and the clients' think time are the run's; only the bank and row of each access change.
python3 sd_map.py sd_trace.txt

nds_sdram_mc's costs: a read of an open row 2 clk a word; of a bank holding another row +6 (PRECHARGE, tRP, ACTIVE, tRCD);
of a closed bank +1. A write chain opens its row (its bank's open row closed first) and closes it."""
import sys
from collections import Counter

BASE = lambda w: ((w >> 21) & 3, (w >> 8) & 0x1FFF | (w >> 23) << 13)


def xor(f):
    """a mapping: the bank XOR f(word address), the row unchanged (a bijection as long as f reads row bits only)"""
    def m(w):
        b, r = BASE(w)
        return b ^ (f(w) & 3), r
    return m


MAPS = {
    'as built': BASE,
    'VRAM A-D apart (w16:15)': xor(lambda w: w >> 15),
    'A-D apart, ring/spill moved (^w19)': xor(lambda w: (w >> 15) ^ ((w >> 19) & 1) * 2),
    'row bits (w9:8)': xor(lambda w: w >> 8),
    'row bits (w10:9)': xor(lambda w: w >> 9),
    'A-D ^ row bits 9:8': xor(lambda w: (w >> 15) ^ (w >> 8)),
    'A-D ^ row bits 11:10': xor(lambda w: (w >> 15) ^ (w >> 10)),
    'A-D ^ row bits 12:11 ^ w19': xor(lambda w: (w >> 15) ^ (w >> 11) ^ ((w >> 19) & 1) * 2),
}


def main():
    acc, lines = [], 0
    for l in open(sys.argv[1]):
        p = l.split()
        if p[0] == 'L':
            lines += 1
        elif len(p) == 5:
            acc.append((p[0], int(p[1]), int(p[2], 16), int(p[3])))
    n = Counter((a[0], a[1]) for a in acc)
    print(f'{lines} lines, accesses a line:', {f'{k[0]}{k[1]}': round(v / lines, 1) for k, v in sorted(n.items())})
    print(f'{"mapping":38s} {"read hits":>9s} {"conflicts/line":>14s} {"closed/line":>11s} {"chain PRE/line":>14s} {"clk/line":>8s}')
    for name, m in MAPS.items():
        row = [None] * 4
        hit = conf = clos = pre = 0
        for t, port, w, k in acc:
            b, r = m(w)
            if t == 'R':
                if row[b] == r:
                    hit += 1
                elif row[b] is None:
                    clos += 1
                else:
                    conf += 1
                row[b] = r
            else:
                if row[b] is not None:
                    pre += 1
                row[b] = None
        rd = max(1, hit + conf + clos)
        print(f'{name:38s} {hit / rd:9.1%} {conf / lines:14.1f} {clos / lines:11.1f} {pre / lines:14.1f} {(conf * 6 + clos + pre * 3) / lines:8.0f}')


if __name__ == '__main__':
    main()
