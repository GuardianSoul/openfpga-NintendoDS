#!/usr/bin/env python3
"""Compare the DoS golem RAM-dump card's snapshot with the melonDS reference (docs/game-faults.md, DoS section).

    golem_ramcmp.py CARD [--ref DIR] [--base ADDR] [--alg crc32|sum32]

CARD is either
  - a raw main-RAM image (the card's snapshot as decoded: bytes from --base, default 0x02000000; a full 4 MiB
    image or any part that covers the fields), or
  - a JSON file with any of these keys (what decode_log.py prints for the card, once its layout is settled):
      "objects": [{"res": int, "frame": int, "raw": hex?}, ...]   the 24 effect objects at 0x020e1b50 (+104, +116)
      "anim512": hex                                              the first 512 bytes at 0x023106d0
      "blocks":  [int, ...]  or  {"0x2290000": int, ...}           one checksum per 64 KiB from 0x02290000
      "alg":     "crc32" | "sum32"                                 the card's block checksum (default --alg)

The reference (build/hwlog/ref-dos-golem, README there) is melonDS from dos-pre at frames 104/106/108/112, the
golem active, each taken at the entry of the effect-object draw loop 0x0200d7b4. Fields the reference shows
varying between those frames are reported as "varies naturally" rather than as a mismatch.

Checks:
  objects   +104 (resource id) and +116 (frame index) per slot. The pool is reused, so exact equality is not
            expected; each object is checked for plausibility instead: its resource's animation exists in the
            reference, the frame index is below that animation's frame count (255 = idle), and the frame's part
            count is what the reference animation holds (no loaded animation has more than 15 parts)
  anim      the first 512 bytes of animation 0x023106d0 and its 20 frame entries (count, parts, part pointer)
  blocks    each 64 KiB block of 0x02290000-0x0235FFFF (the animation heap): equal / differs
  ram       (raw image only) every 64 KiB block of the image against the reference: equal / differs / varies
            naturally in the reference
"""
import argparse
import json
import struct
import sys
import zlib
from pathlib import Path

POOL, NOBJ, STRIDE = 0x020E1B50, 24, 0x2A0
ANIM = 0x023106D0
LO, HI = 0x02290000, 0x02360000
RESTAB_PTR, RESTAB_OFF = 0x0208AC20, 0x5A80
MAXPARTS = 15


def blk_sum(b, alg):
    if alg == 'rotx':      # the RAM-dump card (log 0x0208, nds_ramdump): c = 0; per little-endian word c = rotl32(c, 1) ^ word
        c = 0
        for x in struct.unpack(f'<{len(b) // 4}I', b):
            c = ((c << 1 | c >> 31) & 0xFFFFFFFF) ^ x
        return c
    if alg == 'crc32':
        return zlib.crc32(b)
    return sum(struct.unpack(f'<{len(b) // 4}I', b)) & 0xFFFFFFFF


class Ram:
    def __init__(self, data, base):
        self.d, self.base = data, base

    def has(self, a, n=1):
        return self.base <= a and a + n <= self.base + len(self.d)

    def b(self, a, n):
        return self.d[a - self.base:a - self.base + n] if self.has(a, n) else None

    def u8(self, a):
        return self.d[a - self.base] if self.has(a) else None

    def u16(self, a):
        return struct.unpack_from('<H', self.d, a - self.base)[0] if self.has(a, 2) else None

    def s16(self, a):
        return struct.unpack_from('<h', self.d, a - self.base)[0] if self.has(a, 2) else None

    def u32(self, a):
        return struct.unpack_from('<I', self.d, a - self.base)[0] if self.has(a, 4) else None


def anim_of(ram, res):
    tab = ram.u32(RESTAB_PTR)
    if tab is None or res is None or not 0 <= res < 512:
        return None
    an = ram.u32(tab + RESTAB_OFF + 16 * res + 12)
    if an is None or not ram.has(an, 8):
        return None
    n, ft = ram.u16(an), ram.u32(an + 4)
    if ft is None or n is None or n > 4096 or not ram.has(ft, 12 * max(n, 1)):
        return None
    return an, n, ft


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('card')
    ap.add_argument('--ref', default=str(Path(__file__).resolve().parents[2] / 'build/hwlog/ref-dos-golem'))
    ap.add_argument('--base', type=lambda s: int(s, 0), default=0x02000000)
    ap.add_argument('--alg', choices=('crc32', 'sum32', 'rotx'), default='crc32')
    a = ap.parse_args()

    ref_dir = Path(a.ref)
    frames = sorted(int(p.stem[6:]) for p in ref_dir.glob('main_f*.bin'))
    if not frames:
        sys.exit(f'no reference images in {ref_dir}')
    refs = {f: Ram((ref_dir / f'main_f{f}.bin').read_bytes(), 0x02000000) for f in frames}
    r0 = refs[frames[0]]

    raw, js = None, {}
    cp = Path(a.card)
    if cp.suffix == '.json':
        js = json.loads(cp.read_text())
    else:
        raw = Ram(cp.read_bytes(), a.base)
    alg = js.get('alg', a.alg)
    bad = 0

    # objects
    print(f'objects (pool 0x{POOL:08x}, {NOBJ} x 0x{STRIDE:x}; reference frames {frames}):')
    for k in range(NOBJ):
        o = POOL + k * STRIDE
        if raw is not None:
            res, fi = raw.s16(o + 104), raw.s16(o + 116)
            src = raw
        elif 'objects' in js and k < len(js['objects']):
            res, fi = js['objects'][k].get('res'), js['objects'][k].get('frame')
            src = None
        else:
            continue
        refv = sorted({(refs[f].s16(o + 104), refs[f].s16(o + 116)) for f in frames})
        an = anim_of(src or r0, res)
        note = []
        if an is None:
            note.append('resource has no animation in the reference' if src is None else 'resource has no animation')
            ok = False
        else:
            anaddr, n, ft = an
            if fi == 255:
                note.append('idle (255)')
                ok = True
            elif fi is None or not 0 <= fi < n:
                note.append(f'frame index {fi} outside 0..{n - 1}')
                ok = False
            else:
                parts = (src or r0).u8(ft + 12 * fi + 3)
                rparts = r0.u8(ft + 12 * fi + 3) if anim_of(r0, res) == an else None
                note.append(f'anim 0x{anaddr:08x} frame {fi}/{n}, parts {parts}' +
                            (f' (reference {rparts})' if rparts is not None and rparts != parts else ''))
                ok = parts is not None and parts <= MAXPARTS and (rparts is None or rparts == parts)
        exact = (res, fi) in refv
        bad += not ok
        print(f'  {k:2d} 0x{o:08x} res {res} frame {fi}: {"ok" if ok else "BAD"}'
              f'{" (as in the reference)" if exact else ""}; {"; ".join(note)}; reference {refv}')

    # animation 0x023106d0
    ref512 = r0.b(ANIM, 512)
    c512 = raw.b(ANIM, 512) if raw is not None else (bytes.fromhex(js['anim512']) if 'anim512' in js else None)
    if c512 is not None:
        eq = c512 == ref512
        bad += not eq
        print(f'anim 0x{ANIM:08x} first 512 bytes: {"match" if eq else "MISMATCH"}')
        if not eq:
            diffs = [i for i in range(min(len(c512), 512)) if c512[i] != ref512[i]]
            print(f'  {len(diffs)} bytes differ, first at +0x{diffs[0]:x}' if diffs else '  length differs')
    # the RAM-dump card's JSON (decode_log.py --dump-json): the animation's first 32 bytes, its frame table read
    # through the card's own +4 pointer (60 words) and frame 0's parts (22 words) read through the card's pointer
    if 'anim_head' in js:
        h = bytes.fromhex(js['anim_head'])
        eq = h == ref512[:len(h)]
        bad += not eq
        n, ft = r0.u16(ANIM), r0.u32(ANIM + 4)
        cn, cft = struct.unpack_from('<HxxI', h)
        print(f'anim 0x{ANIM:08x} first {len(h)} bytes: {"match" if eq else "MISMATCH"}: count {cn} (reference {n}),'
              f' frame table at 0x{cft:08x} (reference 0x{ft:08x})')
        rft = [r0.u32(ft + 4 * k) for k in range(60)]
        cft_w = js.get('ftab', [])
        nd = sum(1 for x, y in zip(cft_w, rft) if x != y)
        bad += nd != 0
        print(f'  frame table words (the card read them at its own pointer 0x{cft:08x}): {60 - nd} of 60 equal to the'
              f' reference table at 0x{ft:08x}' + (' (0xBAD0BAD0: the card\'s pointer is outside main RAM, not read)'
                                                   if cft_w and all(x == 0xBAD0BAD0 for x in cft_w) else ''))
        pp = r0.u32(ft + 8)
        rp = [r0.u32(pp + 4 * k) for k in range(22)]
        cp_w = js.get('parts0', [])
        nd = sum(1 for x, y in zip(cp_w, rp) if x != y)
        bad += nd != 0
        print(f'  frame 0 parts words: {22 - nd} of 22 equal to the reference at 0x{pp:08x}')
    if raw is not None:
        n, ft = r0.u16(ANIM), r0.u32(ANIM + 4)
        cn, cft = raw.u16(ANIM), raw.u32(ANIM + 4)
        print(f'anim frame table: count {cn} (reference {n}), table 0x{(cft or 0):08x} (reference 0x{ft:08x})')
        for i in range(n):
            re_, ce = r0.b(ft + 12 * i, 12), raw.b(ft + 12 * i, 12)
            if ce != re_:
                bad += 1
                print(f'  frame {i}: MISMATCH card {ce.hex() if ce else None} reference {re_.hex()} '
                      f'(parts {ce[3] if ce else None} / {re_[3]})')
        print(f'  {n} frame entries compared')

    # heap blocks
    print(f'heap blocks 0x{LO:08x}-0x{HI - 1:08x} ({alg}):')
    cb = js.get('blocks')
    for i, ad in enumerate(range(LO, HI, 0x10000)):
        refs_c = {blk_sum(refs[f].b(ad, 0x10000), alg) for f in frames}
        if raw is not None and raw.has(ad, 0x10000):
            c = blk_sum(raw.b(ad, 0x10000), alg)
        elif isinstance(cb, list) and i < len(cb):
            c = cb[i]
        elif isinstance(cb, dict) and (hex(ad) in cb or f'0x{ad:08x}' in cb):
            c = cb.get(hex(ad), cb.get(f'0x{ad:08x}'))
        else:
            continue
        st = 'match' if c in refs_c else ('VARIES NATURALLY (reference differs between frames)' if len(refs_c) > 1
                                          else 'MISMATCH')
        bad += st == 'MISMATCH'
        print(f'  0x{ad:08x} {c:08x}: {st}')

    # whole image
    if raw is not None:
        print('whole image, 64 KiB blocks:')
        nat = mis = eq = 0
        for ad in range(max(raw.base, 0x02000000), min(raw.base + len(raw.d), 0x02400000), 0x10000):
            if not raw.has(ad, 0x10000):
                continue
            rs = {refs[f].b(ad, 0x10000) for f in frames}
            c = raw.b(ad, 0x10000)
            if c in rs:
                eq += 1
            elif len(rs) > 1:
                nat += 1
                print(f'  0x{ad:08x} differs (varies naturally in the reference)')
            else:
                mis += 1
                ndiff = sum(1 for x, y in zip(c, next(iter(rs))) if x != y)
                print(f'  0x{ad:08x} MISMATCH ({ndiff} bytes differ)')
        print(f'  {eq} equal, {nat} differ where the reference varies, {mis} mismatch')
    print(f'{bad} bad field(s)')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
