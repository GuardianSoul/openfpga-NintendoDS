#!/usr/bin/env python3
"""gen_skip.py SEED [BLOCKS] > x.s: random ARM9 code of conditional instructions (arm9_core SKP): every kind with more than one step, a load or
a product, right behind and some clocks behind whatever writes the flags (ALU, S on a product, MSR, a return with ^). Data r0-r5, pointers r6-r9
(cached and uncached main RAM, DTCM, cached again), r10 a jump's address, r11 the hash (the exit code, to be compared between builds)."""
import os, random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 150
D, P = range(6), (6, 7, 8, 9)
BUF = {6: 0x02020800, 7: int(os.environ.get('UNC') or '0x02430000', 0) + 0x800, 8: 0x0B001000, 9: 0x02040800}
CC = "eq ne cs cc mi pl vs vc hi ls ge lt gt le".split()
o = print
o(".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE")
for p in P:
    o(f" ldr r0, ={BUF[p] - 2048}\n ldr r1, ={R.getrandbits(32)}\n mov r2, #0\n1: add r1, r1, r1, ror #7\n eor r1, r1, r2\n str r1, [r0, r2, lsl #2]\n add r2, r2, #1\n cmp r2, #1024\n bne 1b")
o(" mov r11, #0")
for p in P: o(f" ldr r{p}, ={BUF[p]}")
for d in D: o(f" ldr r{d}, ={R.getrandbits(32)}")
o(" b 2f\n .ltorg\n2:")
lab = 0


def rg(n): return R.sample(D, n)
def lst(a, b): return ", ".join(f"r{x}" for x in sorted(rg(R.randint(a, b))))


def flags():
    d, e, f, g = rg(4)
    k = R.random()
    if k < .45: o(f" cmp r{d}, r{e}" + R.choice(("", ", lsl #1", ", asr #3", ", ror #7")))
    elif k < .55: o(f" subs r{d}, r{d}, r{e}")
    elif k < .62: o(f" movs r{d}, r{e}, lsr r{f}")
    elif k < .72: o(f" muls r{d}, r{e}, r{f}")
    elif k < .80: o(f" {R.choice(('smulls', 'umlals'))} r{d}, r{e}, r{f}, r{g}")
    elif k < .90: o(f" msr cpsr_f, r{d}")
    else: o(f" cmp{R.choice(CC)} r{d}, r{e}")


def one(c):
    global lab
    d, e, f, g = rg(4); p = R.choice(P); off = R.choice((0, 4, 8, -4, 12, 64)); z = 2 * R.randrange(3); k = R.randrange(24)
    if k < 4: o(f" ldr{R.choice(('', '', 'b', 'h', 'sb', 'sh'))}{c} r{d}, [r{p}, #{off}]{R.choice(('', '!'))}")
    elif k == 4: o(f" str{R.choice(('', 'b', 'h'))}{c} r{d}, [r{p}], #{off}")
    elif k < 7: o(f" {R.choice(('ldm', 'ldm', 'stm'))}{R.choice(('ia', 'db', 'ib', 'da'))}{c} r{p}{R.choice(('', '!'))}, {{{lst(1, 6)}}}")
    elif k == 7: o(f" mul{c} r{d}, r{e}, r{f}")
    elif k == 8: o(f" mla{R.choice(('', 's'))}{c} r{d}, r{e}, r{f}, r{g}")
    elif k == 9: o(f" {R.choice(('umull', 'smull', 'umlal', 'smlals', 'smlal', 'umulls'))}{c} r{d}, r{e}, r{f}, r{g}")
    elif k == 10: o(f" smlalbt{c} r{d}, r{e}, r{f}, r{g}")
    elif k == 11: o(f" swp{R.choice(('', 'b'))}{c} r{d}, r{e}, [r{p}]")
    elif k == 12: o(f" {R.choice(('ldrd', 'strd'))}{c} r{z}, r{z + 1}, [r{p}, #{off * 2}]")
    elif k == 13: o(f" orr{R.choice(('', 's'))}{c} r{d}, r{e}, r{f}, ror r{g}")
    elif k == 14: o(f" {R.choice(('qadd', 'qsub', 'qdadd'))}{c} r{d}, r{e}, r{f}")
    elif k == 15: o(f" msr{c} cpsr_f, r{d}")
    elif k == 16: o(f" mrs{c} r{d}, cpsr")
    elif k in (17, 18, 19, 20):                    # a jump that may not be taken, over some code
        lab += 1; l = f"j{lab}"; o(f" ldr r10, ={l}"); t = R.randrange(6)
        if t in (0, 3): o(f" str r10, [r{p}]"); flags(); o(f" ldr{c} pc, [r{p}]")
        elif t == 1: o(f" str r10, [r{p}, #4]"); flags(); o(f" ldmia{c} r{p}, {{r{d}, pc}}")
        elif t == 2: o(f" bx{c} r10")
        elif t == 4:                               # a return: the flags come from the SPSR
            o(f" msr spsr_cxsf, #0xD3\n msr spsr_f, r{d}\n str r10, [r{p}, #4]"); flags(); o(f" ldmia{c} r{p}, {{r{e}, pc}}^")
        else: o(f" blx{c} r10")
        for _ in range(R.randint(1, 4)): one(R.choice(CC) if R.random() < .5 else "")
        o(f"{l}:")
    elif k == 21: o(f" add{c} r{p}, r{p}, #{R.choice((0, 4))}")
    else: o(f" add{c} r{d}, r{e}, r{f}, lsl #{R.randint(0, 5)}")


for b in range(N):
    for i in range(R.randint(4, 9)):
        if R.random() < .6: flags()
        for _ in range(R.choice((0, 0, 0, 1, 2, 3))): o(" nop")
        c = R.choice(CC); c2 = CC[CC.index(c) ^ 1]
        for _ in range(R.randint(1, 5)): one(R.choice((c, c, c2, R.choice(CC), "")))
    for r in (*D, *P): o(f" add r11, r{r}, r11, ror #{5 + r}")
    o(" mrs r10, cpsr\n eor r11, r11, r10, ror #11")
    for p in P: o(f" ldr r{p}, ={BUF[p]}")
    o(f" b 2f\n .ltorg\n2:")
for p in P:
    o(f" ldr r0, ={BUF[p] - 2048}\n mov r2, #1024\n1: ldr r1, [r0], #4\n add r11, r1, r11, ror #3\n subs r2, r2, #1\n bne 1b")
o(" ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg")
