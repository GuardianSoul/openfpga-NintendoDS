#!/usr/bin/env python3
"""What the last load before a save state was made ended at (sw/savestate/ss.h, struct ss from step on).
    tools/ds/ss_why.py STATE.sta [LOADED.sta]     LOADED: the file that load was asked for: where its checksum went wrong"""
import struct, sys

REC = 0x258                 # offsetof(struct ss, step)


def state(f):
    d = open(f, 'rb').read(); i = d.find(b'NDSS')
    if i < 0:
        sys.exit(f'{f}: no DS state')
    return d[i:i + struct.unpack_from('<I', d, i + 8)[0]]


def record(s):
    p = 0xC800
    for _ in range((struct.unpack_from('<I', s, 20)[0] + 0x18000 + 0x4000 + 0xA4000) // 0x4000):
        p += 4 + (struct.unpack_from('<I', s, p)[0] + 3 & ~3)
    return struct.unpack_from('<19I', s, p + 4 + 0x1000 + REC)


def sums(s):
    x, r = 0, {}
    for p in range(0x800, len(s), 4):
        x = ((x << 1 | x >> 31) & 0xFFFFFFFF) ^ struct.unpack_from('<I', s, p)[0]
        if (p + 4) % 0x80000 == 0 or p + 4 == len(s):
            r[p >> 19] = x
    return r


if __name__ == '__main__':
    r = record(state(sys.argv[1])); step, frames, rom7, aux7, h, game, x = r[0], r[1], r[2], r[3], r[4:10], r[10], r[11:]
    if step == 0:
        print('no load since the start (or a program without this record)'); sys.exit()
    if step > 5:
        print(f'no record: step {step:08x}'); sys.exit()
    t = struct.pack('<I', h[4]).decode('latin1'), struct.pack('<I', game).decode('latin1')
    print({1: 'NOT TAKEN: waited for the card or the ARM7', 2: 'REFUSED: the header or the checksum', 3: 'cut off while it unpacked',
           4: 'loaded', 5: 'a damaged block, main RAM already partly written'}[step], f'after {frames} looks')
    print(f'the ARM7 at the last look: ROMCTRL {rom7:08x} (block under way {rom7 >> 31}), AUXSPICNT {aux7 & 0xFFFF:04x}, EXMEMSTAT {aux7 >> 16:04x} (card the ARM7\'s {aux7 >> 27 & 1})')
    if step > 1:
        print(f'header read: magic {h[0]:08x} version {h[1]} bytes {h[2]} sum {h[3]:08x} game {t[0]!r} main {h[5]:x}; the game running {t[1]!r}')
        last = (h[2] - 1) >> 19 if 0 < h[2] <= 0x400000 else 0
        print('checksum', 'right' if x[last] == h[3] else f'WRONG: {x[last]:08x}', '(after each 512 KiB:', ' '.join(f'{v:08x}' for v in x[:last + 1]) + ')')
        if len(sys.argv) > 2:
            for k, v in sums(state(sys.argv[2])).items():
                print(f'  the file at {k * 512} to {k * 512 + 512} KiB: {v:08x}', 'same' if v == x[k] else 'DIFFERENT')
