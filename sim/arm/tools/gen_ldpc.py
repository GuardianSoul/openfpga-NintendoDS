#!/usr/bin/env python3
"""gen_ldpc.py SEED [BLOCKS] > x.s: random ARM9 block loads with write-back whose list has the base AND the PC (ARMv5 writes the base back in a step of its own and loads the PC behind
it: arm9_core's ustep 2/3, TBW), all four address modes, from cached and uncached main RAM and VRAM, among loads and stores just before; some with a condition that fails, some without the
base in the list, some into Thumb. For ldwb_test.sh with GEN=ldpc. r11 folds every loaded register and the base; a jump to a wrong place adds to it or runs into the time limit."""
import random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 60
B = (0x02040000, 0x02040000, 0x02430000, 0x06820000)
o = print
o(".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE\n mov r11, #0\n b 2f\n .ltorg\n2:")
for i in range(N):
    for j in range(R.randint(1, 3)):
        n = f"{i}_{j}"; a = R.choice(B) + 4 * R.randint(24, 500); rn = R.randint(0, 10); k = R.random()
        l = sorted(set(R.sample(range(11), R.choice((0, 0, 1, 1, 2, 4, 7)))) - {rn} | ({rn} if k < 0.85 else set())); m = R.choice(("ia", "ib", "da", "db")); c = len(l) + 1
        lo = {"ia": a, "ib": a + 4, "da": a - 4 * c + 4, "db": a - 4 * c}[m]; th = R.random() < 0.25; fail = R.random() < 0.12
        for x in range(-1, c + 1):                            # (the words around the list too: a step too far or too short jumps to L_bad)
            o(f" ldr r12, =L_{'bad' if x in (-1, c) else 'ok'}{n}{' + 1' if th and x not in (-1, c) else ''}" if x in (-1, c - 1, c) else f" ldr r12, ={R.getrandbits(32)}")
            o(f" ldr r14, ={lo + 4 * x}\n str r12, [r14]")
        if R.random() < 0.5: o(f" ldr r14, ={lo & ~31}\n mcr p15, 0, r14, c7, c14, 1")          # (its line written back and out: the load misses)
        for r in l:
            if r != rn: o(f" mov r{r}, #{R.randint(0, 255)}")
        o(f" ldr r{rn}, ={a}\n cmp r{rn}, #0")
        if R.random() < 0.4: o(f" ldr r14, [r{rn}, #{4 * R.randint(-20, 20)}]")
        if R.random() < 0.4: o(f" str r11, [r{rn}, #{4 * R.randint(20, 60)}]")
        o(f" ldm{m}{'eq' if fail else ''} r{rn}!, {{{', '.join(f'r{x}' for x in l + [15])}}}")
        o(f" add r11, r11, #{16 if fail else 256}\n b L_end{n}\nL_bad{n}:\n add r11, r11, #4096\n b L_end{n}")
        o(f" .balign 4\nL_ok{n}:")
        if th: o(f" .thumb\n bx pc\n nop\n .arm")
        o(f"L_end{n}:")
        for r in sorted(set(l) | {rn}): o(f" add r11, r{r}, r11, ror #{3 + r}")
    o(" b 2f\n .ltorg\n2:")
o(" ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg")
