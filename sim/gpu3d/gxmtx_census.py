#!/usr/bin/env python3
"""gxmtx_census.py GX.BIN...: the matrix commands of a census trace by matrix mode, and what they cost a frame on the DS (R205: single
commands follow melonDS's exact model within a cycle; run 3's MTX_MULT_4x4) against the front's fixed table (gpu3d_gxfront CHEAP). System cycles"""
import sys, struct
from collections import Counter
NP = {0x10: 1, 0x12: 1, 0x13: 1, 0x14: 1, 0x16: 16, 0x17: 12, 0x18: 16, 0x19: 12, 0x1A: 9, 0x1B: 3, 0x1C: 3}
NAME = {0x12: 'POP', 0x14: 'RESTORE', 0x15: 'IDENTITY', 0x16: 'LOAD_4x4', 0x17: 'LOAD_4x3', 0x18: 'MULT_4x4', 0x19: 'MULT_4x3', 0x1A: 'MULT_3x3',
        0x1B: 'SCALE', 0x1C: 'TRANS'}
TABLE = {0x12: 36, 0x14: 36, 0x15: 17, 0x16: 32, 0x17: 32, 0x18: 16, 0x19: 61, 0x1A: 65, 0x1B: 35, 0x1C: 64}
def ds(c, m):
    if c in (0x12, 0x14): return 18 if m == 3 else 36
    if c == 0x15: return 1 if m == 3 else 19
    if c == 0x16: return 26 if m == 3 else 34
    if c == 0x17: return 19 if m == 3 else 30
    if m == 3: return 33
    return 65 if m == 2 and c != 0x1B else 35
for path in sys.argv[1:]:
    d = open(path, 'rb').read(); i, mode, left, frames, n = 8, 0, 0, 0, Counter()
    while i < len(d):
        k = d[i:i + 1]; i += 1
        if k == b'C':
            c, v = d[i], struct.unpack_from('<I', d, i + 1)[0]; i += 5
            if c == 0x10: mode = v & 3
            elif c in NAME:
                left = left - 1 if left else NP.get(c, 1) - 1
                if left == 0: n[c, mode] += 1
        elif k == b'F': i += 20 + 1 + 64 + 16 + 4 + 4 + 32 + 4 + 4; frames += 1
        elif k == b'V': i += 4 + 9 + 656 * 1024
        else: sys.exit(f'{path}: record {k!r} at {i - 1}')
    f = max(frames, 1); a = sum(TABLE[c] * x for (c, m), x in n.items()) / f; b = sum(ds(c, m) * x for (c, m), x in n.items()) / f
    slow = sum(max(0, TABLE[c] - ds(c, m)) * x for (c, m), x in n.items()) / f
    print(f'{"/".join(path.split("/")[-3:-1]):28s} frames {frames:3d}  table {a:8.0f}  DS {b:8.0f}  too slow by {slow:7.0f}  too fast by {slow - (a - b):7.0f}   ' +
          ' '.join(f'{NAME[c]}.{m}:{x / f:.0f}' for (c, m), x in sorted(n.items(), key=lambda q: -q[1] * abs(TABLE[q[0][0]] - ds(*q[0])))[:6]))
