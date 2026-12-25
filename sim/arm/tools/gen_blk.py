#!/usr/bin/env python3
"""gen_blk.py SEED [BLOCKS] > x.s: random ARM9 block loads of 2 to 10 words from palette, VRAM and OAM addresses, from every word of a line and
over its end, among single loads, stores behind them, block stores and block loads from main RAM uncached and cached (arm9_mem's block reads
outside main RAM, RDP bits 1 and 2; CPU_TM 262144), for ldwb_test.sh with GEN=blk. r11 folds every loaded word and is the exit code."""
import random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 120
B = (0x05000000, 0x06820000, 0x07000000, 0x06000000, 0x02430000, 0x02040000)       # (uncached main RAM, cached main RAM)
o = print
o(".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE\n mov r11, #0")
for b in B: o(f" ldr r0, ={b}\n ldr r1, ={R.getrandbits(32)}\n mov r2, #0\n1: add r1, r1, r1, ror #7\n eor r1, r1, r2\n str r1, [r0, r2, lsl #2]\n add r2, r2, #1\n cmp r2, #256\n bne 1b")
o(" b 2f\n .ltorg\n2:")
def lst(n): return sorted(R.sample(range(10), n))
def fold(l): [o(f" add r11, r{r}, r11, ror #{3 + r}") for r in l]
for i in range(N):
    for _ in range(R.randint(3, 7)):
        a = R.choice(B if R.random() < 0.8 else B[4:]) + 4 * R.randint(16, 200); l = lst(R.randint(2, 10)); s = "{" + ", ".join(f"r{x}" for x in l) + "}"; k = R.random()
        o(f" ldr r10, ={a}")
        if k < 0.62:
            o(f" ldm{R.choice(('ia', 'ia', 'ib', 'db'))} r10{R.choice(('', '!'))}, {s}")
            if R.random() < 0.4: o(f" ldr r12, [r10, #{4 * R.randint(-9, 9)}]\n eor r11, r11, r12")
            if R.random() < 0.3: o(f" str r{l[0]}, [r10, #{4 * R.randint(-9, 9)}]")
            fold(l)
        elif k < 0.8: o(f" stmia r10, {s}\n ldmia r10, {s}"); fold(l)
        elif k < 0.9: o(f" ldr r{l[0]}, [r10], #4\n ldr r{l[1]}, [r10]"); fold(l[:2])
        else: o(f" ldrh r{l[0]}, [r10, #2]\n str r{l[0]}, [r10]"); fold(l[:1])
    o(" b 2f\n .ltorg\n2:")
o(" ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg")
