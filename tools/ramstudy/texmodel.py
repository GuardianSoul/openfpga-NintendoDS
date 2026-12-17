#!/usr/bin/env python3
"""3D texture / palette cache sizes on melonDS's texel stream (census --tex-trace, plan-next 19).

    texmodel.py TEX_TRACE

Records (u32): bits 31:30 = 0 texture block (32 B), 1 palette block (32 B), 2 frame mark (bit 16: melonDS skipped
an identical frame; 0xA0000000: a VRAMCNT change, which flushes the core's 3D caches), 3 3D line mark. Caches: 32-byte lines, set = block mod sets, random replacement within a set
(the card's LFSR). Card: texture 16 KiB 2-way (512 lines), palette 256 lines direct-mapped.
Prints misses per rendered frame, and the worst 48-line band's misses (a late-line proxy).
"""
import sys
import numpy as np

TEX = [('T16 2w (card)', 256, 2), ('T24 3w', 256, 3), ('T32 2w', 512, 2), ('T32 4w', 256, 4), ('T64 2w', 1024, 2)]
PAL = [('P256 dm (card)', 256, 1), ('P384 3w', 128, 3), ('P512 dm', 512, 1), ('P512 2w', 256, 2)]


class C:
    def __init__(self, sets, ways):
        self.sets, self.ways = sets, ways
        self.t = [[-1] * ways for _ in range(sets)]
        self.r = 0x1234567
        self.miss = 0

    def flush(self):
        self.t = [[-1] * self.ways for _ in range(self.sets)]

    def acc(self, b):
        s = self.t[b % self.sets]
        if b in s:
            return 0
        self.miss += 1
        if self.ways == 1:
            s[0] = b
        else:
            try:
                s[s.index(-1)] = b
            except ValueError:
                self.r ^= (self.r << 13) & 0xFFFFFFFF; self.r ^= self.r >> 17; self.r ^= (self.r << 5) & 0xFFFFFFFF
                s[self.r % self.ways] = b
        return 1


def main():
    a = np.fromfile(sys.argv[1], dtype='<u4')
    tc = [C(s, w) for _, s, w in TEX]
    pc = [C(s, w) for _, s, w in PAL]
    frames = 0; skipped = 0; started = False
    band = [[0] * (len(TEX) + len(PAL)) for _ in range(4)]      # this frame's misses per 48-line band
    worst = [0] * (len(TEX) + len(PAL)); nt = npal = 0; y = 0; nflush = 0
    def close():
        for k in range(len(worst)):
            worst[k] = max(worst[k], max(b[k] for b in band))
    for v in a.tolist():
        k = v >> 30
        if k == 2 and (v >> 29) & 1:
            nflush += 1
            for c in tc + pc:
                c.flush()
            continue
        if k == 2:
            if started:
                close()
            band = [[0] * len(worst) for _ in range(4)]
            if (v >> 16) & 1:
                skipped += 1
            else:
                frames += 1; started = True
        elif k == 3:
            y = v & 0xFFFF
        elif k == 0:
            nt += 1; bi = min(y // 48, 3)
            for i, c in enumerate(tc):
                band[bi][i] += c.acc(v & 0x3FFFFFFF)
        else:
            npal += 1; bi = min(y // 48, 3)
            for i, c in enumerate(pc):
                band[bi][len(TEX) + i] += c.acc(v & 0x3FFFFFFF)
    if started:
        close()
    f = max(frames, 1)
    print(f'rendered frames {frames} (identical skipped {skipped}); VRAMCNT flushes {nflush}; block changes a frame: texture {nt / f:,.0f}, palette {npal / f:,.0f}')
    for i, (n, s, w) in enumerate(TEX):
        print(f'TEX {n:16s} misses/frame {tc[i].miss / f:9,.0f}  worst band {worst[i]:7,d}')
    for i, (n, s, w) in enumerate(PAL):
        print(f'PAL {n:16s} misses/frame {pc[i].miss / f:9,.0f}  worst band {worst[len(TEX) + i]:7,d}')


if __name__ == '__main__':
    main()
