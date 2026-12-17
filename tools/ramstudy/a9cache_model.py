#!/usr/bin/env python3
"""ARM9 I/D cache sizes on melonDS census traces (arm9.trc: pc, cpsr, r0-r14 per retired instruction; arm9.op: its
word). The card's caches: 32-byte lines, per-set round-robin victims. I caches main RAM proper (0x02000000-0x023FFFFF)
and BIOS9 (0xFFFF0000-); D caches main RAM's first 4 MiB: loads allocate (a fill), store hits dirty the line, store
misses go to the write buffer (no allocate), a dirty victim is written back (the eviction buffer overlaps it with the
fill). Consecutive fetches in one line count once. Fills priced at --clk clk_sys (core-vs-ds R94: 31-33 measured)."""
import struct, sys
sys.path.insert(0, __import__('os').path.dirname(__import__('os').path.abspath(__file__)))
from a7cache_model import cond_ok, shift_imm, loads as loads7
FRAME = 1117170

def stores(op, thumb, pc, r, cpsr):
    def R(i):
        return (pc + (4 if thumb else 8)) & 0xFFFFFFFF if i == 15 else r[i]
    out = []
    if thumb:
        op &= 0xFFFF
        if op >> 12 == 0b0101 and (op >> 9) & 7 in (0, 1, 2):          # STR/STRH/STRB reg
            out.append(R((op >> 3) & 7) + R((op >> 6) & 7))
        elif op >> 11 in (0b01100, 0b01110):                            # STR/STRB imm
            out.append(R((op >> 3) & 7) + ((op >> 6) & 31) * (4 if op >> 11 == 0b01100 else 1))
        elif op >> 11 == 0b10000:                                        # STRH imm
            out.append(R((op >> 3) & 7) + ((op >> 6) & 31) * 2)
        elif op >> 11 == 0b10010:                                        # STR [SP]
            out.append(R(13) + (op & 0xFF) * 4)
        elif op >> 9 == 0b1011010:                                       # PUSH
            n = bin(op & 0x1FF).count('1'); out += [R(13) - 4 * n + 4 * k for k in range(n)]
        elif op >> 11 == 0b11000:                                        # STMIA
            n = bin(op & 0xFF).count('1'); out += [R((op >> 8) & 7) + 4 * k for k in range(n)]
        return [a & 0xFFFFFFFC for a in out]
    if not cond_ok(op >> 28, cpsr):
        return []
    rn = (op >> 16) & 15
    if (op >> 26) & 3 == 1 and not (op >> 20) & 1:                      # STR/STRB
        off = shift_imm(R(op & 15), (op >> 5) & 3, (op >> 7) & 31, (cpsr >> 29) & 1) if (op >> 25) & 1 else op & 0xFFF
        b = R(rn); out.append(b + (off if (op >> 23) & 1 else -off) if (op >> 24) & 1 else b)
    elif (op >> 25) & 7 == 0 and (op >> 7) & 1 and (op >> 4) & 1 and not (op >> 20) & 1 and (op >> 5) & 3 in (1, 3):
        off = ((op >> 4) & 0xF0) | (op & 15) if (op >> 22) & 1 else R(op & 15)   # STRH / STRD
        b = R(rn); a = b + (off if (op >> 23) & 1 else -off) if (op >> 24) & 1 else b
        out += [a, a + 4] if (op >> 5) & 3 == 3 else [a]
    elif (op >> 25) & 7 == 0b100 and not (op >> 20) & 1:                 # STM
        n = bin(op & 0xFFFF).count('1'); b = R(rn); p, u = (op >> 24) & 1, (op >> 23) & 1
        st = b + (4 if p else 0) if u else b - 4 * n + (0 if p else 4); out += [st + 4 * k for k in range(n)]
    elif (op & 0x0FB00FF0) == 0x01000090:                                # SWP
        out.append(R(rn))
    return [a & 0xFFFFFFFC for a in out]

def loads9(op, thumb, pc, r, cpsr):
    out = loads7(op, thumb, pc, r, cpsr)
    if not thumb and cond_ok(op >> 28, cpsr) and (op >> 25) & 7 == 0 and (op & 0xF0) == 0xD0 and not (op >> 20) & 1:
        def R(i):
            return (pc + 8) & 0xFFFFFFFF if i == 15 else r[i]
        off = ((op >> 4) & 0xF0) | (op & 15) if (op >> 22) & 1 else R(op & 15)   # LDRD
        b = R((op >> 16) & 15); a = b + (off if (op >> 23) & 1 else -off) if (op >> 24) & 1 else b
        out += [a & 0xFFFFFFFC, (a + 4) & 0xFFFFFFFC]
    return out

class RR:
    def __init__(s, size, ways):
        s.sets = size // 32 // ways; s.ways = ways
        s.t = [[-1] * ways for _ in range(s.sets)]; s.d = [[0] * ways for _ in range(s.sets)]; s.c = [0] * s.sets
        s.miss = s.wb = 0
    def load(s, ln):
        st = ln % s.sets; t = s.t[st]
        if ln in t: return
        s.miss += 1
        w = t.index(-1) if -1 in t else s.c[st]
        if t[w] != -1 and s.d[st][w]: s.wb += 1
        if -1 not in t: s.c[st] = (s.c[st] + 1) % s.ways
        t[w] = ln; s.d[st][w] = 0
    def store(s, ln):
        st = ln % s.sets; t = s.t[st]
        if ln in t: s.d[st][t.index(ln)] = 1

ICFG = [(16384, 4), (12288, 3), (8192, 4), (8192, 2), (4096, 4)]
DCFG = [(8192, 2), (4096, 2), (4096, 4), (2048, 2)]

def main():
    d, fr, clk = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]) if len(sys.argv) > 3 else 32.0
    trc = open(f'{d}/arm9.trc', 'rb').read(); ops = open(f'{d}/arm9.op', 'rb').read()
    n = min(len(trc) // 68, len(ops) // 4)
    ic = [RR(*c) for c in ICFG]; dc = [RR(*c) for c in DCFG]
    prev = None; last = -1; nl = ns = 0
    for i in range(n):
        pc, cpsr, *regs = struct.unpack_from('<II15I', trc, i * 68)
        op = struct.unpack_from('<I', ops, i * 4)[0]
        thumb = (cpsr >> 5) & 1
        if (pc >> 22) == 0x08 or pc >= 0xFFFF0000:
            ln = pc >> 5
            if ln != last:
                for c in ic: c.load(ln)
            last = ln
        else:
            last = -1
        if prev is not None:
            for a in loads9(op, thumb, pc, prev[1], prev[0]):
                if (a >> 22) == 0x08:
                    nl += 1
                    for c in dc: c.load(a >> 5)
            for a in stores(op, thumb, pc, prev[1], prev[0]):
                if (a >> 22) == 0x08:
                    ns += 1
                    for c in dc: c.store(a >> 5)
        prev = (cpsr, regs)
    print(f'ARM9 {n / fr:,.0f} insn/frame; main-RAM loads {nl / fr:,.0f}, stores {ns / fr:,.0f} /frame')
    for (sz, w), c in zip(ICFG, ic):
        print(f'  I {sz // 1024:2d}K/{w}  fills {c.miss / fr:8,.0f}/frame  {c.miss / fr * clk:9,.0f} clk  {c.miss / fr * clk / FRAME:6.2%}')
    for (sz, w), c in zip(DCFG, dc):
        print(f'  D {sz // 1024:2d}K/{w}  fills {c.miss / fr:8,.0f}/frame  {c.miss / fr * clk:9,.0f} clk  {c.miss / fr * clk / FRAME:6.2%}  dirty victims {c.wb / fr:7,.0f}/frame')

if __name__ == '__main__':
    main()
