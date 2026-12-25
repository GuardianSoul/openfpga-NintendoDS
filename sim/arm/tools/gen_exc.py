#!/usr/bin/env python3
"""gen_exc.py SEED [BLOCKS] > x.s: random ARM9 programs for ldwb_test.sh with GEN=exc: SWI and undefined instructions, executed, failing their
condition, or right behind a taken branch (ARM, BX, a load into the PC), MSR to an SPSR and MRS from it, each right behind loads, stores and
multiplies (CPU_TM 32768), in every privileged mode, and the returns (movs pc, ldmfd ^). The vectors are in the ITCM at 0. r7 folds every
result, the SPSRs of all modes at the end of each block too, and is the exit code. r0 points at a buffer in main RAM, r11 at uncached memory."""
import random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 120
o = print; M = (0xD1, 0xD2, 0xD3, 0xD7, 0xDB); n = 0
o(""".syntax unified
.arm
.include "cp15.inc"
.global _start
_start:
 msr cpsr_c, #0xD3
 CP15_REGIONS
 CP15_ENABLE
 mov r1, #0
 adr r2, vec
 mov r3, #16
1: ldr r4, [r2], #4
 str r4, [r1], #4
 subs r3, r3, #1
 bne 1b
 mov r7, #0
 ldr r0, =0x02430000
 ldr r11, =0x027F0000""")
for m in M: o(f" msr cpsr_c, #{m:#x}\n ldr sp, ={0x02440000 + 0x1000 * m:#x}\n ldr r1, ={R.getrandbits(4) << 28 | R.choice(M):#x}\n msr spsr_fc, r1")
o(""" b start
 .ltorg
vec: b vec
 ldr pc, [pc, #24]
 ldr pc, [pc, #24]
 nop
 nop
 nop
 nop
 nop
 .word 0, und, swi, 0, 0, 0, 0, 0
und: mrs r12, spsr
 add r7, r12, r7, ror #3
 add r7, r7, #1
 movs pc, lr
swi: stmfd sp!, {r1, lr}
 mrs r1, spsr
 add r7, r1, r7, ror #7
 ldmfd sp!, {r1, pc}^
start:""")
lo = lambda: R.randint(1, 6)
CC = ('', '', '', 'eq', 'ne', 'cs', 'mi', 'vc', 'hi', 'ge', 'lt', 'gt')
def before():
    k = R.random(); b = R.choice(("r0", "r0", "r11"))
    if k < 0.35: o(f" ldr r{lo()}, [{b}, #{4 * R.randint(0, 500)}]")
    elif k < 0.5: o(f" str r{lo()}, [{b}, #{4 * R.randint(0, 500)}]")
    elif k < 0.6: o(f" ldmia {b}, {{r1, r2, r3}}")
    elif k < 0.7: o(f" muls r{lo()}, r{lo()}, r{lo()}")
    elif k < 0.9: o(f" adds r{lo()}, r{lo()}, r{lo()}, ror #{R.randint(1, 31)}")
def exc(c):
    o(f" swi{c} #{R.getrandbits(16)}" if R.random() < 0.5 else f" .word {(dict(eq=0, ne=1, cs=2, mi=4, vc=7, hi=8, ge=10, lt=11, gt=12).get(c, 14) << 28) | 0x07F000F0 | R.getrandbits(4):#x}")
for b in range(N):
    for _ in range(R.randint(4, 9)):
        for _ in range(R.randint(0, 2)): before()
        k = R.random()
        if k < 0.35: exc(R.choice(CC))
        elif k < 0.6:                              # behind a taken branch: not executed
            n += 1; t = R.random()
            if t < 0.3: o(f" b 5{n}f")
            elif t < 0.6: o(f" adr r12, 5{n}f\n bx r12")
            elif t < 0.8: o(f" adr r12, 5{n}f\n mov pc, r12")
            else: o(f" adr r12, 5{n}f\n str r12, [r0, #4]\n ldr pc, [r0, #4]")
            for _ in range(R.randint(1, 2)): exc('')
            o(f"5{n}:")
        elif k < 0.8:
            o(f" and r12, r{lo()}, #0xF0000000\n orr r12, r12, #{R.choice(M):#x}"); before()
            o(f" msr{R.choice(CC)} spsr_{R.choice(('f', 'c', 'fc'))}, r12\n mrs r{lo()}, spsr")
        else: o(f" msr cpsr_c, #{R.choice(M):#x}")
        if R.random() < 0.3: o(f" add r7, r{lo()}, r7, ror #11")
    for m in M: o(f" msr cpsr_c, #{m:#x}\n mrs r12, spsr\n add r7, r12, r7, ror #5")
    for r in range(1, 7): o(f" add r7, r{r}, r7, ror #3")
    if b % 8 == 7: o(" b 2f\n .ltorg\n2:")
o(" ldr r1, =0x0F000000\n str r7, [r1]\n1: b 1b\n .ltorg")
