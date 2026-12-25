#!/usr/bin/env python3
"""gen_req1.py SEED [BLOCKS] > x.s: random ARM9 code around requests the memory unit makes wait (A9_CUT 1, 2 and 8: the waiting
request held once, the finished cache operation without a compare, the uncached read buffer's line flag), for ldwb_test.sh with
GEN=req1. SWP / SWPB to cached, uncached and DTCM addresses with register work right behind, MCR c7 (clean, clean and invalidate,
drain, by address and by set) back to back with loads and stores of the same line, MSR behind a waiting store, MRC, uncached
LDM and LDRs across line ends. r11 folds everything and is the exit code."""
import random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 200
D, P = range(6), (6, 7, 8, 9)
BUF = {6: 0x02040800, 7: 0x02430800, 8: 0x0B001000, 9: 0x02050800}      # cached, uncached, DTCM, cached
CC = ["", "", "", "", "eq", "ne", "cs", "mi"]
o = print
o(".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE")
for p in P:
    o(f" ldr r0, ={BUF[p] - 2048}\n ldr r1, ={R.getrandbits(32)}\n mov r2, #0\n1: add r1, r1, r1, ror #7\n eor r1, r1, r2\n str r1, [r0, r2, lsl #2]\n add r2, r2, #1\n cmp r2, #1024\n bne 1b")
o(" mov r11, #0")
for p in P: o(f" ldr r{p}, ={BUF[p]}")
for d in D: o(f" ldr r{d}, ={R.getrandbits(32)}")
o(" b 2f\n .ltorg\n2:")
for b in range(N):
    base = {p: BUF[p] for p in P}
    for i in range(R.randint(6, 14)):
        c = R.choice(CC); k = R.random(); d, e, f = (R.choice(D) for _ in range(3)); p = R.choice(P)
        off = 4 * R.randint(-60, 60)
        if k < 0.20:
            o(f" add r10, r{p}, #{abs(off)}\n swp{R.choice(('', '', 'b'))}{c} r{d}, r{e}, [r10]")
            if R.random() < 0.6: o(f" add r{R.choice(D)}, r{d}, r{e}, ror #{R.randint(1, 30)}")
        elif k < 0.42:                             # cache operations on a line in use
            q = R.choice((6, 9))
            o(f" add r10, r{q}, #{abs(off)}")
            if R.random() < 0.6: o(f" str r{d}, [r10]")
            for _ in range(R.randint(1, 3)):
                o(" mcr p15, 0, " + R.choice(("r10, c7, c10, 1", "r10, c7, c14, 1", "r10, c7, c10, 4", "r10, c7, c5, 1", "r10, c7, c14, 1")))
            if R.random() < 0.3: o(f" and r12, r10, #0x3E0\n mcr p15, 0, r12, c7, c14, 2")
            if R.random() < 0.7: o(f" ldr r{e}, [r10]")
        elif k < 0.50: o(f" str r{d}, [r{p}, #{off}]\n msr cpsr_f, r{e}")
        elif k < 0.54: o(f" ldr r{d}, [r7, #{off}]\n mrc p15, 0, r{e if e != d else (d + 1) % 6}, c0, c0, {R.randint(0, 1)}")
        elif k < 0.70:                             # the uncached buffer's lines
            n = R.randint(2, 5); w = 4 * R.randint(0, 100)
            l = ", ".join(f"r{x}" for x in sorted(R.sample(list(D), n)))
            o(f" add r10, r7, #{w}\n ldm{R.choice(('ia', 'ib'))}{c} r10, {{{l}}}")
            if R.random() < 0.5: o(f" ldr r{d}, [r10, #{4 * R.randint(0, 9)}]")
        elif k < 0.78: o(f" ldr{R.choice(('', 'b', 'h', 'sh'))}{c} r{d}, [r{p}, #{abs(off) // 2 * 2 // 4 * 4}]")
        elif k < 0.86: o(f" str{R.choice(('', 'b', 'h'))}{c} r{d}, [r{p}, #{abs(off)}]")
        elif k < 0.92: o(f" subs r{d}, r{e}, r{f}")
        else: o(f" add{c} r{d}, r{e}, r{f}, lsl #{R.randint(0, 5)}")
    for r in D: o(f" add r11, r{r}, r11, ror #{5 + r}")
    o(" mrs r12, cpsr\n eor r11, r11, r12, lsr #28\n b 2f\n .ltorg\n2:")
for p in P:
    o(f" ldr r0, ={BUF[p] - 2048}\n mov r2, #1024\n1: ldr r1, [r0], #4\n add r11, r1, r11, ror #3\n subs r2, r2, #1\n bne 1b")
o(" ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg")
