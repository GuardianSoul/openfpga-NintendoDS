#!/usr/bin/env python3
"""texans_check.py A.txt [B.txt]: texel answers from nds_gpu3d +texans=FILE ("address data" per answer, "F" per frame).

One log: within each frame, every address must give the same data every time (VRAM texture data does not change
inside a frame here). Two logs (runs that differ only in the texture path's timing, e.g. G3D_TCWF 0 / 1): also every
address both runs read in a frame must give the same data in both. The request order itself may differ (early depth
reads no texel for a pixel already hidden, which depends on timing), so the check is by address, not by line.
Exit 1 on any difference. (C.O.P. v1880, 2026-12-03: the CWF beat-order fault gave 212,851 mismatches of 353,605.)"""
import sys


def frames(path):
    out, cur, bad = [], {}, 0
    for l in open(path):
        l = l.strip()
        if l == 'F':
            out.append(cur)
            cur = {}
        elif l:
            a, d = l.split()
            if a in cur and cur[a] != d:
                bad += 1
            cur[a] = d
    out.append(cur)
    return out, bad


A, ba = frames(sys.argv[1])
print(f'{sys.argv[1]}: {sum(len(f) for f in A)} addresses in {len(A)} frames, {ba} answered differently within a frame')
fail = ba != 0
if len(sys.argv) > 2:
    B, bb = frames(sys.argv[2])
    common = mis = 0
    for p, q in zip(A, B):
        c = set(p) & set(q)
        common += len(c)
        mis += sum(1 for a in c if p[a] != q[a])
    print(f'{sys.argv[2]}: {bb} answered differently within a frame; {common} addresses in both, {mis} with other data')
    fail = fail or bb != 0 or mis != 0
print('FAIL' if fail else 'PASS')
sys.exit(1 if fail else 0)
