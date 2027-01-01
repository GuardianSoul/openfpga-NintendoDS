#!/usr/bin/env python3
"""gen_wbb.py SEED [BLOCKS] > x.s: random ARM9 store runs for sim/ds/a9fab.sh (the real nds_fabric behind arm9_mem): STMs and
runs of single stores one behind the other into uncached and cached main RAM, VRAM, palette, OAM and display registers, so the
write buffer changes its target from word to word, then loads of what was written. r11 is the hash, the exit code."""
import os, random, sys
R = random.Random(int(sys.argv[1])); N = int(sys.argv[2]) if len(sys.argv) > 2 else 120
# pointer: (base, words). VRAM: bank A in LCDC space; palette and OAM drop byte stores, as VRAM does
T = {6: (0x02430000, 1024), 7: (0x02040000, 4096), 8: (0x06800000, 1024), 9: (0x07000000, 256), 10: (0x05000000, 256), 12: (0x04000010, 14)}
if os.environ.get("WBB_IRQ"): T[12] = (0x04000200, 6)         # EXMEMCNT, IME, IE, IF in place of the display's
WT = (0x02020000, 1024)                                           # r7 in some blocks: the write-through area
o = print
o(".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE")
for p, (b, n) in [*T.items(), (0, WT)]:
    o(f" ldr r0, ={b}\n ldr r1, ={R.getrandbits(32)}\n mov r2, #0\n1: add r1, r1, r1, ror #7\n eor r1, r1, r2\n str r1, [r0, r2, lsl #2]\n add r2, r2, #1\n cmp r2, #{n}\n bne 1b")
o(" mov r11, #0")
for d in range(6): o(f" ldr r{d}, ={R.getrandbits(32)}")
o(" b 2f\n .ltorg\n2:")
for b in range(N):
    ps = R.sample(sorted(T), R.choice((1, 1, 2, 3)))
    if R.random() < .6 and 6 not in ps: ps[0] = 6                      # mostly the uncached main RAM among them
    at = {}
    for p in ps:
        b0, n = WT if p == 7 and R.random() < .3 else T[p]; k = R.randrange(0, n - 13) if n > 14 else 0
        if n > 14 and R.random() < .6: k &= ~7                         # a line's start
        at[p] = k; o(f" ldr r{p}, ={b0 + 4 * k}")
    i = {p: 0 for p in ps}
    for _ in range(R.randint(3, 14)):
        p = R.choice(ps); k = R.random()
        if k < .35:
            n = R.choice((2, 3, 4, 6)); l = sorted(R.sample(range(6), n)); m = R.choice(("ia", "ia", "ib"))
            if i[p] + n > 11: i[p] = 0
            o(f" add lr, r{p}, #{4 * i[p]}\n stm{m} lr, {{{', '.join(f'r{x}' for x in l)}}}"); i[p] += n
        elif k < .85:
            for _ in range(R.randint(1, 6)):
                if i[p] > 12: i[p] = 0
                sz = R.choice(("", "", "", "", "h", "b")) if p != 12 else ""
                o(f" str{sz} r{R.randrange(6)}, [r{p}, #{4 * i[p] + (2 if sz == 'h' and R.random() < .5 else R.randrange(4) if sz == 'b' else 0)}]"); i[p] += R.choice((1, 1, 1, 1, 0, 2))
                if len(ps) > 1 and R.random() < .3: p = R.choice(ps)
        elif k < .93: o(f" ldr r{R.randrange(6)}, [r{p}, #{4 * R.randrange(12)}]")
        else: o(f" add r{R.randrange(6)}, r{R.randrange(6)}, r{R.randrange(6)}, ror #{R.randrange(1, 31)}")
    for p in ps:
        if R.random() < .7: o(f" ldmia r{p}, {{r0-r5}}\n add r11, r0, r11, ror #3\n add r11, r3, r11, ror #5\n eor r11, r11, r5")
    for d in range(6): o(f" add r11, r{d}, r11, ror #{5 + d}")
    if b % 6 == 5: o(" b 2f\n .ltorg\n2:")
for p, (b, n) in [*T.items(), (0, WT)]:
    o(f" ldr r0, ={b}\n ldr r2, ={n}\n1: ldr r1, [r0], #4\n add r11, r1, r11, ror #3\n subs r2, r2, #1\n bne 1b")
o(" ldr r1, =0x0F000000\n str r11, [r1]\n1: b 1b\n .ltorg")
