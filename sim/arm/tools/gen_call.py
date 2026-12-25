#!/usr/bin/env python3
"""gen_call.py SEED [FUNCS] > x.s: random ARM9 functions that call each other as a compiled game does (arm9_core BLK1): pushes and
pops of random lists with lr or pc, conditional returns, locals, struct copies (LDM with its base in the list, STM), calls by BL
and through pointers, loads and stores to cached, uncached and DTCM objects. Half the functions lie in ITCM (section .itcm, copied at
the start), the stack in DTCM or in cached main RAM. r11.. after every call go into the hash; the hash is the exit code."""
import os, random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 24
OBJ = [0x02020800 + 0x4000, int(os.environ.get('UNC', '0x02480000'), 0), 0x0B001000, 0x02050000]
SP = R.choice((0x0B003FC0, 0x0B003FC0, 0x02070000))
CC = [""] * 6 + ["eq", "ne", "cs", "mi", "gt", "le", "lt"]
SCR = [0, 1, 2, 3, 12]
o = print
o(""".syntax unified
.arm
.include "cp15.inc"
.global _start
.section .text
_start:
 msr cpsr_c, #0xD3
 CP15_REGIONS
 mov r0, #0x20
 mcr p15, 0, r0, c9, c1, 1   @ ITCM 32 MB, as games have it: 0x01FF8000 is its mirror
 CP15_ENABLE
 ldr r0, =__itcm_lma
 ldr r1, =__itcm_vma
 ldr r2, =__itcm_end
1: ldr r3, [r0], #4
 str r3, [r1], #4
 cmp r1, r2
 blo 1b""")
for b in OBJ:
    o(f" ldr r0, ={b}\n ldr r1, ={R.getrandbits(32)}\n mov r2, #0\n1: add r1, r1, r1, ror #7\n eor r1, r1, r2\n str r1, [r0, r2, lsl #2]\n add r2, r2, #1\n cmp r2, #256\n bne 1b")
o(f" ldr sp, ={SP}")
for r in range(4, 12): o(f" ldr r{r}, ={R.getrandbits(32)}")
o(" mov r12, #0\n str r12, [sp, #-8]!")
for k in range(10):
    o(f" ldr r0, ={R.choice(OBJ)}\n ldr r1, ={R.getrandbits(32)}\n bl f{R.randrange(0, 3)}\n ldr r12, [sp]\n add r12, r0, r12, ror #3")
    for r in range(4, 12): o(f" add r12, r{r}, r12, ror #{r}")
    o(" add r12, sp, r12, ror #1\n str r12, [sp]\n b 1f\n .ltorg\n1:")
o(" ldr r11, [sp]")
for b in OBJ: o(f" ldr r0, ={b}\n mov r2, #256\n1: ldr r1, [r0], #4\n add r11, r1, r11, ror #3\n subs r2, r2, #1\n bne 1b")
o(" ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg")


def lst(l): return "{" + ", ".join("lr" if r == 14 else "pc" if r == 15 else f"r{r}" for r in sorted(l)) + "}"


for f in range(N):
    sec = ".itcm" if f % 2 else ".text"
    o(f'.section {sec}, "ax", %progbits\n .balign {R.choice((4, 4, 32))}\nf{f}:')
    sv = sorted(R.sample(range(4, 12), R.choice((1, 1, 2, 3, 4, 5, 8)))); this = sv[0]; loc = 4 * R.choice((0, 1, 4, 5, 8, 35))
    use = [r for r in sv if r != this] + SCR
    o(f" push {lst(sv + [14])}")
    if loc: o(f" sub sp, sp, #{loc}")
    o(f" mov r{this}, r0")
    for r in use:
        if r not in (0, 1): o(f" add r{r}, r1, #{r}" if R.random() < .5 else f" ldr r{r}, [r{this}, #{4 * R.randrange(0, 200)}]")
    calls = 0
    for i in range(R.randint(6, 18)):
        c = R.choice(CC); k = R.random(); d, e, g = (R.choice(use) for _ in range(3)); off = 4 * R.randrange(0, 200)
        if k < .20: o(f" ldr{c} r{d}, [r{this}, #{off}]")
        elif k < .25: o(f" ldrsh{c} r{d}, [r{this}, #{R.randrange(0, 120) * 2}]")
        elif k < .38: o(f" str{c} r{d}, [r{this}, #{off}]")
        elif k < .42: o(f" strh{c} r{d}, [r{this}, #{R.randrange(0, 120) * 2}]")
        elif k < .56:                              # a struct copy: the load's base in its own list, or not
            n = R.randint(2, 4); l = sorted(R.sample([0, 1, 2, 3], n)); b = R.choice(l) if R.random() < .7 else 12
            o(f" add r{b}, r{this}, #{4 * R.randrange(0, 60)}\n ldmia r{b}, {lst(l)}")
            if loc >= 16 and R.random() < .5: o(f" add r12, sp, #{4 * R.randrange(0, loc // 4 - 3)}")
            else: o(f" add r12, r{this}, #{4 * R.randrange(0, 60)}")
            o(f" stm{R.choice(('ia', 'ia', 'ia', 'ib'))} r12, {lst(l)}" if loc != 16 else f" stmia r12, {lst(l)}")
            if R.random() < .3 and loc < 20: o(f" stmia r12!, {lst(l)}")
        elif k < .60: o(f" umull r{R.choice([0, 1])}, r{R.choice([2, 3])}, r{e}, r{g}")
        elif k < .64: o(f" cmp r{d}, #{R.randrange(0, 256)}" if R.random() < .5 else f" ands r{d}, r{e}, #{1 << R.randrange(0, 31)}")
        elif k < .78 and calls < 2 and f + 1 < N:
            t = R.randrange(f + 1, min(N, f + 7)); calls += 1
            o(f" mov r0, r{this}" + (f"\n add r0, r0, #{4 * R.randrange(0, 4)}" if False else ""))
            if R.random() < .6: o(f" bl f{t}")
            else: o(f" ldr r3, =f{t}\n blx r3")
            for r in (1, 2, 3, 12): o(f" add r{r}, r0, #{r}")
        elif k < .82 and loc: o(f" str r{d}, [sp, #{4 * R.randrange(0, loc // 4)}]")
        elif k < .86: o(f" mul{c} r{d}, r{e if e != d else use[(use.index(d) + 1) % len(use)]}, r{g}")
        else: o(f" add{c} r{d}, r{e}, r{g}, ror #{R.randrange(1, 31)}")
    fold = [r for r in use if r != 0]
    o(" mov r0, r0, ror #5")
    for r in fold: o(f" eor r0, r{r}, r0, ror #{r + 1}")
    if loc and R.random() < 2:                     # nothing of the locals that was never written may reach the hash
        pass
    how = R.random()
    if how < .4:                                   # a conditional return, then the other one
        o(f" ands r1, r0, #{1 << R.randrange(0, 31)}")
        if loc: o(f" addeq sp, sp, #{loc}")
        o(f" popeq {lst(sv + [14])}\n bxeq lr\n str r0, [r{this}, #{4 * R.randrange(0, 200)}]")
    if loc: o(f" add sp, sp, #{loc}")
    if how < .7: o(f" pop {lst(sv + [14])}\n bx lr")
    else: o(f" pop {lst(sv + [15])}")
    o(" .ltorg")
