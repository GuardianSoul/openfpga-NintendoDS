#!/usr/bin/env python3
"""gen_thumb.py SEED [FUNCS] > x.s: random Thumb functions for the ARM9 (arm9_core TLS: one Thumb expansion for the head of the fetch queue): every
format, all fourteen conditions with branches over a few instructions and back in loops, taken or not, literals, stack and register lists, calls to Thumb
and to ARM code. A function starts on either half of a word, half of them lie in ITCM, the stack in DTCM or in cached main RAM. The registers after every
call and the memory go into the hash; the hash is the exit code (sim/arm/tools/ldwb_test.sh, GEN=thumb)."""
import os, random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 20
OBJ = [0x02020800 + 0x4000, int(os.environ.get('UNC', '0x02480000'), 0), 0x0B001000, 0x02050000]
SP = R.choice((0x0B003FC0, 0x0B003FC0, 0x02070000))
CC = "eq ne cs cc mi pl vs vc hi ls ge lt gt le".split()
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
 mcr p15, 0, r0, c9, c1, 1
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
    o(f" ldr r0, ={R.choice(OBJ)}\n ldr r1, ={R.getrandbits(32)}\n ldr r3, =f{R.randrange(0, 4)}\n blx r3\n ldr r12, [sp]\n add r12, r0, r12, ror #3")
    for r in range(4, 12): o(f" add r12, r{r}, r12, ror #{r}")
    o(" add r12, sp, r12, ror #1\n str r12, [sp]\n b 1f\n .ltorg\n1:")
o(" ldr r11, [sp]")
for b in OBJ: o(f" ldr r0, ={b}\n mov r2, #256\n1: ldr r1, [r0], #4\n add r11, r1, r11, ror #3\n subs r2, r2, #1\n bne 1b")
o(" ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg")
for a in range(4):                                     # short ARM functions, called from Thumb code
    o(f'.section {".itcm" if a % 2 else ".text"}, "ax", %progbits\n .arm\n .balign 4\na{a}:\n adds r0, r0, r1, ror #{a + 3}\n {R.choice(("addmi", "eorcs", "subvs", "orrne"))} r1, r0, r1, lsr #{a + 1}\n bx lr')


def lst(l): return "{" + ", ".join("lr" if r == 14 else "pc" if r == 15 else f"r{r}" for r in sorted(l)) + "}"


L = 0                                                  # local labels, all different
LOW = [0, 1, 2, 3, 4, 5]                               # r7: the object, r6: a second pointer into it, r5 also counts loops


def plain(use):
    """one instruction (or a pair that belongs together) that goes straight on"""
    d, e, g = (R.choice(use) for _ in range(3)); k = R.random(); h = R.choice((8, 9, 10, 12))
    if k < .16: return [f"{R.choice('ands eors lsls lsrs asrs adcs sbcs rors orrs bics'.split())} r{d}, r{e}"]
    if k < .22: return [f"{R.choice(('tst', 'cmp', 'cmn'))} r{d}, r{e}"]
    if k < .26: return [R.choice((f"rsbs r{d}, r{e}, #0", f"mvns r{d}, r{e}", f"muls r{d}, r{e}, r{d}" if d != e else f"mvns r{d}, r{e}"))]
    if k < .34: return [f"{R.choice(('lsls', 'lsrs', 'asrs'))} r{d}, r{e}, #{R.randrange(1, 32)}"]
    if k < .42: return [f"{R.choice(('adds', 'subs'))} r{d}, r{e}, " + (f"r{g}" if R.random() < .5 else f"#{R.randrange(0, 8)}")]
    if k < .52: return [f"{R.choice(('movs', 'cmp', 'adds', 'subs'))} r{d}, #{R.randrange(0, 256)}"]
    if k < .58: return [R.choice((f"mov r{h}, r{e}", f"mov r{d}, r{h}", f"add r{d}, r{h}", f"add r{h}, r{e}", f"cmp r{h}, r{e}", f"cmp r{d}, r{h}", f"mov r{d}, sp"))]
    if k < .63: return [f"ldr r{d}, ={R.getrandbits(32)}"]
    if k < .72: return [f"ldr r{d}, [r7, #{4 * R.randrange(0, 32)}]" if R.random() < .7 else f"ldrb r{d}, [r7, #{R.randrange(0, 32)}]" if R.random() < .5 else f"ldrh r{d}, [r7, #{2 * R.randrange(0, 32)}]"]
    if k < .79: return [f"str r{d}, [r7, #{4 * R.randrange(0, 32)}]" if R.random() < .7 else f"strb r{d}, [r7, #{R.randrange(0, 32)}]" if R.random() < .5 else f"strh r{d}, [r7, #{2 * R.randrange(0, 32)}]"]
    if k < .86: return [f"movs r{d}, #{R.randrange(0, 256) & 0xFC}", f"{R.choice(('ldr', 'ldrsb', 'ldrsh', 'ldrh', 'ldrb', 'str', 'strh', 'strb'))} r{e if e != d else (d + 1) % 5}, [r7, r{d}]"]
    if k < .92:
        l = sorted(R.sample(use, R.randint(1, len(use) - 1))); return ["movs r6, r7", f"adds r6, #{4 * R.randrange(0, 60)}", f"{R.choice(('ldmia', 'stmia'))} r6!, {lst(l)}"]
    if k < .97:
        l = sorted(R.sample(use, R.randint(1, 4))); m = R.sample(use, len(l)); return [f"push {lst(l)}"] + [f"{R.choice(('adds', 'subs'))} r{R.choice(use)}, #{R.randrange(1, 99)}" for _ in range(R.randrange(0, 3))] + [f"pop {lst(m)}"]
    return [f"add r{d}, sp, #{4 * R.randrange(0, 40)}"] if R.random() < .5 else ["sub sp, #8", f"str r{d}, [sp, #4]", f"ldr r{e}, [sp, #4]", "add sp, #8"]


def some(n, use): return [x for _ in range(n) for x in plain(use)]


for f in range(N):
    o(f'.section {".itcm" if f % 2 else ".text"}, "ax", %progbits\n .thumb\n .balign {R.choice((4, 4, 32))}\n' + (" nop\n" if R.random() < .5 else "") + f".thumb_func\nf{f}:")
    sv = sorted(set([5, 6, 7]) | set(R.sample([4], R.randint(0, 1)))); use = [r for r in LOW if r != 4 or 4 in sv]; T = []
    T += [f"push {lst(sv + [14])}", "movs r7, r0"] + [f"adds r{r}, r1, #{r}" if R.random() < .5 else f"ldr r{r}, [r7, #{4 * R.randrange(0, 32)}]" for r in use if r > 1]
    for i in range(R.randint(6, 16)):
        k = R.random(); L += 1
        if k < .30: T += some(R.randint(1, 5), use)
        elif k < .62:                                  # a condition over nothing to six instructions, now and then two in a row
            T += some(R.randint(0, 3), use) + [f"b{R.choice(CC)} .Lt{L}"] + some(R.randint(0, 6), use)
            if R.random() < .3: T += [f"b{R.choice(CC)} .Lt{L}"] + some(R.randint(0, 2), use)
            T += [f".Lt{L}:"]
        elif k < .74:                                  # a loop, its way out on top or at its end
            u = [r for r in use if r != 5]; T += [f"movs r5, #{R.randint(1, 6)}", f".Lt{L}:"] + some(R.randint(0, 4), u)
            if R.random() < .4: T += [f"b{R.choice(CC)} .Lu{L}"] + some(R.randint(0, 3), u)
            T += ["subs r5, #1", f"b{R.choice(('ne', 'gt', 'pl', 'hi'))} .Lt{L}", f".Lu{L}:"]
        elif k < .80: T += [f"b .Lt{L}"] + some(R.randint(0, 3), use) + [f".Lt{L}:"]
        elif k < .90 and f + 1 < N:
            t = R.randrange(f + 1, min(N, f + 7)); near = (t - f) % 2 == 0
            T += ["movs r0, r7"] + ([f"bl f{t}"] if near and R.random() < .6 else [f"ldr r3, =f{t}", "blx r3"]) + ["mov r2, r12", "mov r3, lr", "movs r3, #1"] + (["mov r12, r0"] if R.random() < .5 else [])
        elif k < .97: T += [f"ldr r3, =a{R.randrange(0, 4)}", "blx r3", "movs r3, #3"]
        else: T += [".balign 4", f"adr r{R.choice(use)}, .Lt{L}", f"ldr r{R.choice(use)}, .Lt{L}", f"b .Lu{L}", ".balign 4", f".Lt{L}:", f".word {R.getrandbits(32)}", f".Lu{L}:"]
    T += ["movs r0, #13"] + [x for r in use if r for x in (f"rors r{r}, r0", f"eors r{r}, r{r - 1 if r - 1 in use and r > 1 else 5}")] + [f"eors r0, r{r}" for r in use if r]
    if R.random() < .5: T += [f"cmp r0, r1", f"b{R.choice(CC)} .Le{f}", f"pop {lst(sv + [15])}", f".Le{f}:"]
    T += [f"pop {lst(sv + [15])}"] if R.random() < .6 else [f"pop {lst(sv)}", "pop {r3}", "bx r3"]
    o("\n".join(" " + x if x[0] != "." or x.startswith(".balign") or x.startswith(".word") else x for x in T) + "\n .balign 4\n .ltorg")
