#!/usr/bin/env python3
"""gen_ldwb.py SEED [BLOCKS] > x.s: random ARM9 code around loads that write their base back (arm9_core BB).
Data registers r0-r5, pointers r6-r9 (cached and uncached main RAM, DTCM, cached again), r11 the hash. Every block ends by
folding all registers into r11, the program by folding the buffers; r11 is the exit code, to be compared between builds."""
import os, random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 150
D, P = range(6), (6, 7, 8, 9)
BUF = {6: 0x02020800, 7: int(os.environ.get('UNC', '0x02430000'), 0) + 0x800, 8: 0x0B001000, 9: 0x02040800}
CC = ["", "", "", "", "", "eq", "ne", "cs", "mi", "gt", "ls"]
o = print
o(".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE")
for p in P:
    o(f" ldr r0, ={BUF[p] - 2048}\n ldr r1, ={R.getrandbits(32)}\n mov r2, #0\n1: add r1, r1, r1, ror #7\n eor r1, r1, r2\n str r1, [r0, r2, lsl #2]\n add r2, r2, #1\n cmp r2, #1024\n bne 1b")
o(" mov r11, #0")
for p in P: o(f" ldr r{p}, ={BUF[p]}")
for d in D: o(f" ldr r{d}, ={R.getrandbits(32)}")
o(" b 2f\n .ltorg\n2:")


def regs(n, no): return sorted(R.sample([d for d in D if d not in no], n))


for b in range(N):
    ok = set(P)                                    # pointers that still point into their buffer
    for i in range(R.randint(6, 16)):
        c = R.choice(CC); k = R.random(); d, e, f = (R.choice(D) for _ in range(3))
        if not ok: break
        p = R.choice(sorted(ok)); off = R.choice((4, 4, 8, -4, 12, -8, 32))
        sz = R.choice(("", "", "", "b", "h", "sb", "sh"))
        if k < 0.36:                               # load with write-back
            m = R.choice((f"[r{p}], #{off}", f"[r{p}, #{off}]!"))
            o(f" ldr{sz}{c} r{d}, {m}")
        elif k < 0.40:                             # register offset, write-back
            o(f" mov r{d}, #{R.choice((4, 8))}\n ldr{c} r{e}, " + (f"[r{p}], r{d}" if d != e else f"[r{p}, r{d}]!"))
        elif k < 0.52:
            l = ", ".join(f"r{x}" for x in regs(R.randint(1, 5), ()))
            o(f" {R.choice(('ldm', 'ldm', 'stm'))}{R.choice(('ia', 'db', 'ib', 'da'))}{c} r{p}!, {{{l}}}")
        elif k < 0.58: o(f" str{c} r{d}, " + R.choice((f"[r{p}], #{off}", f"[r{p}]", f"[r{p}, #{off}]!")))
        elif k < 0.68: o(f" add{c} r{d}, r{p}, r{e}" + R.choice(("", ", lsl #3", ", ror #9")))       # reads the base
        elif k < 0.72: o(f" eor{c} r{d}, r{e}, r{p}, lsr #{R.randint(1, 30)}")
        elif k < 0.76: o(f" add{c} r{p}, r{p}, #{abs(off)}")                                          # writes the base
        elif k < 0.79:                             # a load over a pointer some instructions ago written back
            q = R.choice(sorted(ok))
            if len(ok) > 1 and q != p: ok.discard(q); o(f" ldr r{q}, [r{p}], #{off}")
        elif k < 0.81: o(f" ldr{c} r{d}, [r{p}]")
        elif k < 0.86: o(f" cmp r{d}, r{e}" if R.random() < .5 else f" subs r{d}, r{e}, r{f}")
        elif k < 0.90: o(f" mul{c} r{d}, r{e if e != d else (d + 1) % 6}, r{f}")
        elif k < 0.93: o(f" mov{c} r{d}, r{e}, ror r{f}")
        elif k < 0.95 and len(ok) > 1:
            ok.discard(p); o(f" ldr r{p}, [r{p}], #0" if False else f" mov r{p}, r{e}")
        else: o(f" add{c} r{d}, r{e}, r{f}, lsl #{R.randint(0, 5)}")
    for r in (*D, *P): o(f" add r11, r{r}, r11, ror #{5 + r}")
    for p in P: o(f" ldr r{p}, ={BUF[p]}")
    o(f" b 2f\n .ltorg\n2:")
for p in P:
    o(f" ldr r0, ={BUF[p] - 2048}\n mov r2, #1024\n1: ldr r1, [r0], #4\n add r11, r1, r11, ror #3\n subs r2, r2, #1\n bne 1b")
o(" ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg")
