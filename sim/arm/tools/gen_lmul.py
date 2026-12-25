#!/usr/bin/env python3
"""gen_lmul.py SEED [BLOCKS] > x.s: random ARM9 multiplies (arm9_core A9_CUT 4: the long product in two halves), for
ldwb_test.sh with GEN=lmul. Every form with a 64-bit result or an accumulate, with S, conditions, edge values and the results
used at once; r11 folds the registers and the flags (N, Z, C, V, Q) after every block and is the exit code."""
import random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 300
D = range(8); EDGE = (0, 1, 0xFFFFFFFF, 0x80000000, 0x7FFFFFFF, 0xFFFF, 0x10000, 0xFFFF0000, 0x8000, 0x80008000, 0x7FFF8000, 0x00010001)
CC = ["", "", "", "", "eq", "ne", "cs", "mi", "vs", "gt"]
o = print
o(".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE\n mov r11, #0\n ldr r10, =0x02020800")
def val(): return R.choice(EDGE) if R.random() < 0.45 else R.getrandbits(32)
for d in D: o(f" ldr r{d}, ={val()}")
o(" b 2f\n nop\n nop\n nop\n nop\n .ltorg\n2:")
for b in range(N):
    for _ in range(R.randint(1, 3)): o(f" ldr r{R.choice(D)}, ={val()}")
    for i in range(R.randint(3, 9)):
        lo, hi, m, s = R.sample(list(D), 4); a = R.choice(list(D)); c = R.choice(CC); k = R.random()
        if R.random() < 0.15: s = m
        if k < 0.50: o(f" {R.choice(('umull', 'smull', 'umlal', 'smlal'))}{R.choice(('', 's'))}{c} r{lo}, r{hi}, r{m}, r{s}")
        elif k < 0.60: o(f" smlal{R.choice('bt')}{R.choice('bt')}{c} r{lo}, r{hi}, r{m}, r{s}")
        elif k < 0.70: o(f" smulw{R.choice('bt')}{c} r{lo}, r{m}, r{s}")
        elif k < 0.76: o(f" smlaw{R.choice('bt')}{c} r{lo}, r{m}, r{s}, r{a}")
        elif k < 0.80:                                             # (Q from this SMLAWy alone, near the limit)
            o(f" ldr r{a}, ={R.choice((0x7FFFFFFF, 0x80000000, 0x7FFF0000, 0x80010000, R.getrandbits(32)))}\n msr cpsr_f, #0")
            o(f" smlaw{R.choice('bt')} r{lo}, r{m}, r{s}, r{a}\n mrs r12, cpsr\n eor r11, r12, r11, ror #3")
        elif k < 0.85: o(f" sml{R.choice('a')}{R.choice('bt')}{R.choice('bt')}{c} r{lo}, r{m}, r{s}, r{a}")
        elif k < 0.90: o(f" {R.choice(('mla', 'mlas'))}{c} r{lo}, r{m}, r{s}, r{a}")
        elif k < 0.94: o(f" adc{R.choice(('', 's'))} r{lo}, r{hi}, r{a}")
        elif k < 0.97: o(f" str r{lo}, [r10]\n ldr r{hi}, [r10]")
        else: o(f" eor r{lo}, r{hi}, r{a}, ror #{R.randint(1, 31)}")
    for d in D: o(f" add r11, r{d}, r11, ror #{5 + d}")
    o(" mrs r12, cpsr\n eor r11, r11, r12, lsr #27")
    if R.random() < 0.5: o(" msr cpsr_f, #0")                     # (Q off again)
    o(" b 2f\n nop\n nop\n nop\n nop\n .ltorg\n2:")                 # (the core's checks read the words fetched behind the branch: no data there)
o(" ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg")
