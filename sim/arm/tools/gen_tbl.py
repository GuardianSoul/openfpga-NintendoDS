#!/usr/bin/env python3
"""gen_tbl.py SEED [FUNCS] > x.s: random Thumb functions that call each other by BL and BLX pairs at every halfword alignment, line
ends included, near and far, with loads that wait and register shifts right before the pair and between its halves' lines, for
ldwb_test.sh with GEN=tbl (arm9_core BLT: the prefix's target and the shift amount load without the stall). r7 is the hash."""
import random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 40
o = print
o(""".syntax unified
.arm
.include "cp15.inc"
.global _start
_start:
 msr cpsr_c, #0xD3
 CP15_REGIONS
 CP15_ENABLE
 ldr sp, =0x0B003F00
 ldr r4, =0x02040000
 ldr r5, =0x02480000
 ldr r6, =0x0B001000
 ldr r7, =0x12345678
 mov r0, #3
 mov r1, #5
 mov r2, #7
 mov r3, #11
 adr r12, 1f + 1
 bx r12
 .ltorg
 .thumb
1:""")
def body(n):
    for _ in range(n):
        d, e = R.randint(0, 3), R.randint(0, 3); k = R.random()
        if k < 0.3: o(f" ldr r{d}, [r{R.randint(4, 6)}, #{4 * R.randint(0, 31)}]")
        elif k < 0.45: o(f" str r{d}, [r{R.randint(4, 6)}, #{4 * R.randint(0, 31)}]")
        elif k < 0.7: o(f" {R.choice(('lsls', 'lsrs', 'asrs', 'rors'))} r{d}, r{e}")
        elif k < 0.85: o(f" adds r{d}, r{e}, r{R.randint(0, 3)}")
        else: o(f" eors r7, r{d}\n adds r7, r7, r{e}")
order = list(range(N)); lvl = {f: i for i, f in enumerate(order)}
def call(i):
    t = R.randint(i + 1, min(N - 1, i + 6)) if i + 1 < N else None
    if t is None: return
    if arm[t]: o(f" blx f{t}")
    else: o(f" bl f{t}")
arm = [R.random() < 0.2 for _ in range(N)]
for r in range(12):
    body(R.randint(0, 3)); o(f" bl f{R.choice([i for i in range(8) if not arm[i]] or [0])}" if not all(arm[:8]) else " nop")
    o(" eors r7, r0\n adds r7, r7, r1\n eors r7, r2\n adds r7, r7, r3")
o(" b 9f\n .align 2\n9: ldr r1, =0x0F000000\n str r7, [r1]\n8: b 8b\n .ltorg")
place = list(range(N)); R.shuffle(place)
for i in place:
    o(f" .space {2 * R.randint(0, 40) + (4096 if R.random() < 0.2 else 0)}")
    if arm[i]:
        o(f" .align 2\n .arm\n .type f{i}, %function\nf{i}:\n push {{r0, lr}}\n ldr r{R.randint(0, 3)}, [r{R.randint(4, 6)}, #{4 * R.randint(0, 40)}]")
        o(f" eor r7, r7, r{R.randint(0, 3)}, lsl r{R.randint(0, 3)}\n pop {{r0, pc}}\n .thumb")
        continue
    o(f" .balign 2\n .thumb_func\nf{i}:\n push {{r0, lr}}")
    for _ in range(R.randint(1, 2)):
        body(R.randint(0, 6)); call(i)
    body(R.randint(0, 3)); o(" pop {r0, pc}")
