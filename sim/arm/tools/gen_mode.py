#!/usr/bin/env python3
"""gen_mode.py SEED [BLOCKS] > x.s: random ARM9 programs for ldwb_test.sh with GEN=mode: mode changes (all modes but USR) with r8-r14 written and
read right around them (the banks, CPU_TM 1024), LDM/STM of the user bank, base write-back, and shifts by a register, whose amount the
instruction before often makes (0, 1-31, 32, 33 and up; CPU_TM 2048). r0 points at a buffer in main RAM; r7 folds every register of every
bank at the end of each block and is the exit code."""
import random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 120
o = print; M = (0xD1, 0xD2, 0xD3, 0xD7, 0xDB, 0xDF)
o(".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE\n mov r7, #0\n ldr r0, =0x02430000")
def init():
    for m in M:
        o(f" msr cpsr_c, #{m:#x}")
        for r in (range(8, 15) if m in (0xD1, 0xDF) else (13, 14)): o(f" ldr r{r}, ={R.getrandbits(32):#x}")
    for r in range(1, 7): o(f" ldr r{r}, ={R.getrandbits(32):#x}")
hi = lambda: R.choice((8, 9, 10, 12, 13, 13, 14, 14)); lo = lambda: R.randint(1, 6)
def reg(): return hi() if R.random() < 0.6 else lo()
def amount(r):
    k = R.random()
    if k < 0.25: o(f" mov r{r}, #{R.choice((0, 1, 2, 31, 32, 33, 64, 255, 254, 224))}")
    elif k < 0.6: o(f" and r{r}, r{reg()}, #{R.choice((31, 63, 255))}")
    elif k < 0.7: o(f" str r{reg()}, [r0, #{4 * R.randint(0, 15)}]\n ldrb r{r}, [r0, #{R.randint(0, 63)}]")
def shift():
    s = lo(); amount(s)
    if R.random() < 0.3: o(f" add r{lo()}, r{reg()}, r{reg()}")
    d, a, b = reg(), reg(), reg(); t = R.choice(("lsl", "lsr", "asr", "ror"))
    o(f" {R.choice(('adds', 'eors', 'subs', 'adcs', 'orrs', 'bics', 'rsbs'))} r{d}, r{a}, r{b}, {t} r{R.choice((s, s, s, reg()))}")
    if R.random() < 0.5: o(f" {R.choice(('adc', 'addcs', 'submi', 'eorne'))} r{reg()}, r{reg()}, r{d}")
def alu():
    d = reg(); o(f" {R.choice(('add', 'eor', 'sub', 'rsb'))} r{d}, r{reg()}, r{reg()}, {R.choice(('lsl', 'ror', 'lsr'))} #{R.randint(1, 31)}"); return d
def block():
    m = R.choice(M); u = lambda: "{" + ", ".join(f"r{x}" for x in sorted(R.sample((8, 9, 10, 11, 12, 13, 14), R.randint(1, 4)))) + "}"
    k = R.random()
    if m != 0xDF and k < 0.4: o(f" stmia r0, {u()}^\n nop")
    elif m != 0xDF and k < 0.8: o(f" ldmia r0, {u()}^\n nop")
    else: b = lo(); o(f" add r{b}, r0, #{4 * R.randint(0, 8)}\n {R.choice(('ldmia', 'stmia'))} r{b}!, {u()}\n add r{lo()}, r{b}, r{reg()}")
def mem():
    b = R.choice((1, 13, 14)); o(f" add r{b}, r0, #{4 * R.randint(0, 8)}\n {R.choice(('ldr', 'str'))} r{R.choice((2, 3, 8, 12))}, [r{b}], #{4 * R.randint(1, 4)}\n eor r{reg()}, r{b}, r{reg()}")
for b in range(N):
    if b % 8 == 0: init()
    for _ in range(R.randint(5, 12)):
        k = R.random()
        if k < 0.35:
            if R.random() < 0.6: alu()
            o(f" msr cpsr_c, #{R.choice(M):#x}")
            if R.random() < 0.6: o(f" {R.choice(('add', 'eor'))} r{reg()}, r{hi()}, r{hi()}")
        elif k < 0.7: shift()
        elif k < 0.8: block()
        elif k < 0.9: mem()
        else: alu()
    for m in M:
        o(f" msr cpsr_c, #{m:#x}")
        for r in (range(8, 15) if m in (0xD1, 0xDF) else (13, 14)): o(f" add r7, r{r}, r7, ror #5")
    for r in range(1, 7): o(f" add r7, r{r}, r7, ror #3")
    if b % 4 == 3: o(" b 2f\n .ltorg\n2:")
o(" ldr r1, =0x0F000000\n str r7, [r1]\n1: b 1b\n .ltorg")
