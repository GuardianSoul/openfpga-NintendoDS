#!/usr/bin/env python3
"""ARM7 SRAM-cache model on melonDS's ARM7 instruction stream (census --trace-dir D --trace-op 1).

    a7cache_model.py TRACE_DIR [--frames N] [--wramcnt W] [--clk 26] [--configs SPEC,...]

The 3D build keeps ARM7 WRAM, shared WRAM and BIOS7 in the Pocket's async SRAM behind a fetch and a data cache
(nds_arm7_port: 16-byte lines, direct-mapped, write-through data cache, loads only miss; ds-rules R187). This replays
the DS's demand (melonDS's retired ARM7 instructions: each one's fetch word, and the loads decoded from the instruction
word with the registers before it) through cache options and prices each miss at --clk clk_sys (R187's measured line
fill + replay, 26). Stores never stall here (posted through the port's FIFO; a store hit updates the line).

SPEC: FETCH_BYTES/WAYS:DATA_BYTES/WAYS, e.g. 512/1:256/1 (the card), 1024/1:1024/1 (option A).
The result is the SRAM refusal per frame, as a share of a frame's 1,117,170 clk_sys, for the DS's instruction count;
the core's own +a7prof "refused" (SRAM-backed) is the measured counterpart.
"""
import argparse
import struct
import sys
from pathlib import Path

FRAME = 1117170


def sram(a, wramcnt):
    """the SRAM byte address the port caches an ARM7 address at, or None (not SRAM-backed)"""
    if a < 0x4000:
        return 0x18000 + a                      # BIOS7
    top = a >> 24
    if top == 3:
        if a & 0x00800000:
            return a & 0xFFFF                   # ARM7 WRAM 0x03800000-
        # shared WRAM window 0x03000000-0x037FFFFF, as WRAMCNT gives it to the ARM7
        if wramcnt == 3:
            return a & 0xFFFF                   # none: the window mirrors ARM7 WRAM
        if wramcnt == 0:
            return 0x10000 + (a & 0x7FFF)       # all 32 KiB
        if wramcnt == 1:
            return 0x10000 + (a & 0x3FFF)       # first half
        return 0x14000 + (a & 0x3FFF)           # second half
    return None


class Cache:
    def __init__(self, size, ways, line=16):
        self.sets = size // line // ways
        self.ways = ways
        self.tags = [[] for _ in range(self.sets)]  # most recent first
        self.miss = 0
        self.acc = 0

    def access(self, a):
        ln = a >> 4
        s = ln % self.sets
        t = self.tags[s]
        self.acc += 1
        if ln in t:
            if t[0] != ln:
                t.remove(ln); t.insert(0, ln)
            return True
        self.miss += 1
        t.insert(0, ln)
        if len(t) > self.ways:
            t.pop()
        return False

    def touch(self, a):
        """a store: updates a cached line, allocates nothing"""
        pass


def cond_ok(c, cpsr):
    n, z, cf, v = (cpsr >> 31) & 1, (cpsr >> 30) & 1, (cpsr >> 29) & 1, (cpsr >> 28) & 1
    return [z, not z, cf, not cf, n, not n, v, not v, cf and not z, (not cf) or z, n == v, n != v,
            (not z) and n == v, z or n != v, True, False][c]


def shift_imm(val, typ, amt, c):
    if typ == 0:
        return (val << amt) & 0xFFFFFFFF
    if typ == 1:
        return 0 if amt == 0 else val >> amt
    if typ == 2:
        amt = 32 if amt == 0 else amt
        return ((val - (1 << 32)) >> amt if val >> 31 else val >> amt) & 0xFFFFFFFF if amt < 32 else (0xFFFFFFFF if val >> 31 else 0)
    if amt == 0:
        return ((c << 31) | (val >> 1)) & 0xFFFFFFFF
    return ((val >> amt) | (val << (32 - amt))) & 0xFFFFFFFF


def loads(op, thumb, pc, r, cpsr):
    """the addresses a retired instruction loads from (words), given the registers before it"""
    def R(i):
        return (pc + (4 if thumb else 8)) & 0xFFFFFFFF if i == 15 else r[i]
    out = []
    if thumb:
        op &= 0xFFFF
        if op >> 11 == 0b01001:                       # LDR Rd, [PC, #imm]
            out.append(((pc + 4) & ~2) + (op & 0xFF) * 4)
        elif op >> 12 == 0b0101 and (op >> 9) & 7 in (3, 4, 5, 6, 7):   # LDRSB/LDR/LDRH/LDRB/LDRSH reg
            out.append(R((op >> 3) & 7) + R((op >> 6) & 7))
        elif op >> 11 in (0b01101, 0b01111):          # LDR/LDRB imm
            sc = 4 if op >> 11 == 0b01101 else 1
            out.append(R((op >> 3) & 7) + ((op >> 6) & 31) * sc)
        elif op >> 11 == 0b10001:                     # LDRH imm
            out.append(R((op >> 3) & 7) + ((op >> 6) & 31) * 2)
        elif op >> 11 == 0b10011:                     # LDR Rd, [SP, #imm]
            out.append(R(13) + (op & 0xFF) * 4)
        elif op >> 9 == 0b1011110:                    # POP
            n = bin(op & 0x1FF).count('1')
            out += [R(13) + 4 * k for k in range(n)]
        elif op >> 11 == 0b11001:                     # LDMIA
            n = bin(op & 0xFF).count('1')
            out += [R((op >> 8) & 7) + 4 * k for k in range(n)]
        return [a & 0xFFFFFFFC for a in out]
    if not cond_ok(op >> 28, cpsr):
        return []
    rn = (op >> 16) & 15
    if (op >> 26) & 3 == 1 and (op >> 20) & 1:       # LDR/LDRB
        if (op >> 25) & 1:
            off = shift_imm(R(op & 15), (op >> 5) & 3, (op >> 7) & 31, (cpsr >> 29) & 1)
        else:
            off = op & 0xFFF
        b = R(rn)
        a = b + (off if (op >> 23) & 1 else -off) if (op >> 24) & 1 else b
        out.append(a)
    elif (op >> 25) & 7 == 0 and (op >> 7) & 1 and (op >> 4) & 1 and (op >> 5) & 3 and (op >> 20) & 1:   # LDRH/SB/SH
        off = ((op >> 4) & 0xF0) | (op & 15) if (op >> 22) & 1 else R(op & 15)
        b = R(rn)
        out.append(b + (off if (op >> 23) & 1 else -off) if (op >> 24) & 1 else b)
    elif (op >> 25) & 7 == 0b100 and (op >> 20) & 1:  # LDM
        n = bin(op & 0xFFFF).count('1')
        b = R(rn)
        p, u = (op >> 24) & 1, (op >> 23) & 1
        start = b + (4 if p else 0) if u else b - 4 * n + (0 if p else 4)
        out += [start + 4 * k for k in range(n)]
    elif (op & 0x0FB00FF0) == 0x01000090:             # SWP
        out.append(R(rn))
    return [a & 0xFFFFFFFC for a in out]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('trace')
    ap.add_argument('--frames', type=float, required=True, help='frames the trace covers')
    ap.add_argument('--wramcnt', type=int, default=3)
    ap.add_argument('--clk', type=float, default=26.0)
    ap.add_argument('--configs', default='512/1:256/1,1024/1:1024/1,2048/1:1024/1,4096/1:2048/1,4096/4:2048/4,'
                                         '8192/4:4096/4,16384/4:8192/4')
    a = ap.parse_args()
    d = Path(a.trace)
    trc = open(d / 'arm7.trc', 'rb').read()
    ops = open(d / 'arm7.op', 'rb').read()
    n = min(len(trc) // 68, len(ops) // 4)
    cfgs = []
    for spec in a.configs.split(','):
        f, dd = spec.split(':')
        fb, fw = map(int, f.split('/'))
        db, dw = map(int, dd.split('/'))
        cfgs.append((spec, Cache(fb, fw), Cache(db, dw)))
    prev = None
    nf = nl = 0
    region = {'wram': 0, 'bios': 0, 'other': 0}
    for i in range(n):
        pc, cpsr, *regs = struct.unpack_from('<II15I', trc, i * 68)
        op = struct.unpack_from('<I', ops, i * 4)[0]
        thumb = (cpsr >> 5) & 1
        fa = sram(pc, a.wramcnt)
        if fa is not None:
            nf += 1
            region['bios' if pc < 0x4000 else 'wram'] += 1
            for _, fc, _ in cfgs:
                fc.access(fa)
        else:
            region['other'] += 1
        if prev is not None:
            for la in loads(op, thumb, pc, prev[2], prev[1]):
                sa = sram(la & 0xFFFFFFFF, a.wramcnt)
                if sa is not None:
                    nl += 1
                    for _, _, dc in cfgs:
                        dc.access(sa)
        prev = (pc, cpsr, regs)
    fr = a.frames
    print(f'{d.name}: {n / fr:,.0f} ARM7 instructions/frame; SRAM fetches {nf / fr:,.0f}/frame '
          f'(WRAM {region["wram"] / fr:,.0f}, BIOS {region["bios"] / fr:,.0f}, other {region["other"] / fr:,.0f}); '
          f'SRAM loads {nl / fr:,.0f}/frame')
    print(f'{"option (fetch/ways:data/ways)":32s} {"fetch miss/fr":>13s} {"data miss/fr":>12s} {"refused share":>13s}')
    for spec, fc, dc in cfgs:
        fm, dm = fc.miss / fr, dc.miss / fr
        print(f'{spec:32s} {fm:13,.0f} {dm:12,.0f} {(fm + dm) * a.clk / FRAME:13.1%}')


if __name__ == '__main__':
    main()
