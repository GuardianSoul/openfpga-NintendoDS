#!/usr/bin/env python3
"""ARM9 I-cache sizes on melonDS's ARM9 instruction stream (census --trace-dir: arm9.trc), plan-next 19.

    icache9.py TRACE_DIR FRAMES

Fetches of main RAM (0x02xxxxxx) and BIOS9 (0xFFFFxxxx) are cached (ITCM and the rest are not); 32-byte lines,
4-way, random replacement. Consecutive fetches in one line count once (a line fill serves them).
"""
import sys
import numpy as np

CFG = [('I8 4w (DS)', 8192), ('I16 4w (card)', 16384), ('I32 4w', 32768)]


def main():
    d, fr = sys.argv[1], int(sys.argv[2])
    rec = np.memmap(f'{d}/arm9.trc', dtype='<u4', mode='r')
    pc = np.array(rec[0::17], dtype=np.uint32)
    cached = ((pc >> 24) == 0x02) | (pc >= 0xFFFF0000)
    ln = (pc[cached] >> 5)
    keep = np.ones(len(ln), dtype=bool); keep[1:] = ln[1:] != ln[:-1]
    ln = ln[keep].tolist()
    print(f'{len(pc) / fr:,.0f} ARM9 instructions/frame, cached share {cached.mean():.1%}, line changes {len(ln) / fr:,.0f}/frame')
    for name, size in CFG:
        sets = size // 32 // 4
        t = [[-1] * 4 for _ in range(sets)]; r = 0x2468ACE; miss = 0
        for b in ln:
            s = t[b % sets]
            if b in s:
                continue
            miss += 1
            try:
                s[s.index(-1)] = b
            except ValueError:
                r ^= (r << 13) & 0xFFFFFFFF; r ^= r >> 17; r ^= (r << 5) & 0xFFFFFFFF
                s[r & 3] = b
        print(f'{name:14s} misses/frame {miss / fr:9,.0f}')


if __name__ == '__main__':
    main()
