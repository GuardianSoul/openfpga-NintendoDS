#!/usr/bin/env python3
"""gen_rgnc.py SEED [BLOCKS] > x.s: gen_rgn.py with the D cache cleaned and emptied (by set and way) before each block. gen_rgn.py's answers
depend on which lines a cache kept (dirty lines read through an uncached mirror); and a block names
no byte by two addresses, so caches of any shape must agree. From gen_rgn.py: random ARM9 loads and stores right behind writes of the c6 regions, the C and B bits and the TCM
regions (0 to 2 instructions between), at the borders of those regions, the TCMs and main RAM, for ldwb_test.sh with GEN=rgn
(arm9_mem's region masks, CPU_TM 16). Regions 2-7 take every size from 4 KB to 4 GB, bases aligned to the size and not. The program
lies in main RAM's first 128 KB, which nothing stores to. r11 folds every loaded value and is the exit code."""
import random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 150
o = print
o(".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE\n mov r11, #0")
reg = {1: (0x02000000, 1 << 22)}; dt = (0x0B000000, 1 << 14); it = 1 << 15
def near(a): return (a + 4 * R.randint(-4, 3)) & 0xFFFFFFFC
def addr(store):
    while 1:
        k = R.random()
        if k < 0.5: b, s = reg[R.choice(list(reg))]; a = near(b + R.choice((0, s)))
        elif k < 0.7: a = near(dt[0] + R.choice((0, dt[1])))
        elif k < 0.8: a = near(it)
        elif k < 0.95: a = near(R.choice((0x02000000, 0x02400000, 0x023FF000, 0x02800000, 0x02200000)))
        else: a = 0x02020000 + (R.getrandbits(20) & ~3)
        top = a >> 24
        if top not in (0, 1, 2, 3, 6, 0xB): continue
        if top == 2 and (a & 0x3FFFFC) == 0x3FFF8: continue            # tb_arm's marker of the D cache's shape (cp15.inc D_GEOM)
        inside = dt[0] <= a < dt[0] + dt[1] or a < it
        if store and top == 2 and (a & 0x3FFFFF) < 0x20000 and not inside: continue
        if store and a < 0x100: continue
        return a
def newreg():
    n = R.choice((11, 11, 12, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 21, 22, 23, 25, 31)); s = 2 << n
    b = R.choice((0x02000000, 0x02400000 - s, 0x02400000, 0x023FF000, 0x02000000 - s, 0x02000000 + (R.getrandbits(22) & ~0xFFF), 0x02000000 + (R.getrandbits(22) & ~0xFFF)))
    b &= 0xFFFFF000
    if R.random() < 0.7: b &= ~(s - 1) & 0xFFFFFFFF
    return n, s, b
for b in range(N):
    w = []
    for _ in range(R.randint(1, 3)):
        k = R.random()
        if k < 0.55:
            i = R.randint(2, 7); n, s, base = newreg(); on = R.random() < 0.9
            w.append((base | n << 1 | on, f"c6, c{i}, 0"))
            if on: reg[i] = (base & ~(s - 1) & 0xFFFFFFFF, s)
            else: reg.pop(i, None)
        elif k < 0.65: w.append((R.getrandbits(8), "c2, c0, 0"))
        elif k < 0.75: w.append((R.getrandbits(8), "c3, c0, 0"))
        elif k < 0.9:
            n = R.randint(3, 7); s = 512 << n
            base = R.choice((0x0B000000, 0x02400000 - s, 0x02000000 - s, 0x02040000, 0x023F0000, 0x02200000, 0x02400000 + 0x20000)) & ~(s - 1)
            dt = (base, s); w.append((base | n << 1, "c9, c1, 0"))
        else: n = R.choice((6, 6, 7, 10, 15, 16)); it = 512 << n; w.append((n << 1, "c9, c1, 1"))
    o(" mov r1, #0\n5: mov r0, #0\n6: orr r2, r1, r0\n mcr p15, 0, r2, c7, c14, 2\n add r0, r0, #32\n cmp r0, #4096\n bne 6b\n adds r1, r1, #0x40000000\n bne 5b\n mov r0, #0\n mcr p15, 0, r0, c7, c10, 4")
    for j, (v, _) in enumerate(w): o(f" ldr r{j}, ={v:#x}")
    ac = [(R.random() < 0.45) for _ in range(3)]; ad = [addr(x) for x in ac]
    # one address for each byte: the testbench's memory (and the DS's mirrors) shows the same bytes at several addresses, and what
    # a dirty line hides from an uncached or another cached address depends on the lines kept
    def tcm(a): return dt[0] <= a < dt[0] + dt[1] or a < it
    def line(a): return (a >> 24 & 15, (a & (0x3FFFFF if a >> 24 & 15 == 2 else 0x3FFFF)) >> 5)     # (tb_arm's midx)
    while any(line(x) == line(y) and x >> 5 != y >> 5 and not (tcm(x) and tcm(y)) for x in ad for y in ad): ad = [addr(x) for x in ac]
    for j, a in enumerate(ad): o(f" ldr r{6 + j}, ={a:#x}")
    o(f" ldr r5, ={R.getrandbits(32):#x}")
    for j, (_, c) in enumerate(w): o(f" mcr p15, 0, r{j}, {c}")
    for _ in range(R.choice((0, 0, 0, 1, 2))): o(" add r5, r5, r11, ror #9")
    for j, st in enumerate(ac):
        if st: o(f" str{R.choice(('', '', 'b', 'h'))} r5, [r{6 + j}]")
        else: o(f" ldr r{3 if j else 4}, [r{6 + j}]" + (f"\n add r11, r{3 if j else 4}, r11, ror #7" if R.random() < 0.6 else ""))
    for j, a in enumerate(ad): o(f" ldr r3, [r{6 + j}]\n add r11, r3, r11, ror #5")
    o(" b 2f\n .ltorg\n2:")
o(" ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg")
