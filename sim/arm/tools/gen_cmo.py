#!/usr/bin/env python3
"""gen_cmo.py SEED: random CP15 cache operations with what they must do checked in the program (exit code: how many values were wrong, 0 passes).
Ten lines of two sets, cached at 0x02040000 and uncached through the mirror at 0x02440000 (cp15.inc). The access after an operation follows at
once or a few instructions later, so an operation answered before its work is done shows: memory changed behind an invalidated line, a dirty line
invalidated (its store is lost), cleaned lines read through the mirror, code rewritten and called."""
import random, sys
R = random.Random(int(sys.argv[1])); o = print
C, U, F = 0x02040000, 0x02440000, 0x02050000
LN = [s * 32 + w * 0x400 for s in (3, 4) for w in range(5)]
arch = {}; mem = {}
gap = lambda: [o(R.choice((" mov r7, r7", " add r6, r6, #1", " ldr r7, [sp]"))) for _ in range(R.choice((0, 0, 0, 1, 2, 4)))]
def ck(v): o(f" ldr r2, ={v:#x}\n cmp r0, r2\n addne r12, r12, #1")
def adr(r, a): o(f" ldr {r}, ={a:#x}")
def op(r, c): o(f" mcr p15, 0, {r}, c7, {c}")
def drain(): op("r5", "c10, 4")
def sync(l):
    for w in range(8): mem[l + 4 * w] = arch[l + 4 * w]
def pre(l, *ws):                               # addresses first, so that nothing stands between an operation and the access
    adr("r4", C + l); [adr(f"r{8 + i}", U + w) for i, w in enumerate(ws)]
o(".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE\n mov r12, #0\n mov r5, #0\n ldr sp, =0x0B000100\n str r5, [sp]")
for l in LN:
    adr("r4", U + l)
    for w in range(8):
        v = R.getrandbits(32); arch[l + 4 * w] = mem[l + 4 * w] = v
        o(f" ldr r0, ={v:#x}\n str r0, [r4, #{4 * w}]")
o(" b 2f\n .ltorg\n2:")
for n in range(260):
    l = R.choice(LN); w = 4 * R.randrange(8); k = R.random(); x = R.getrandbits(32)
    if k < 0.22:                               # a store
        adr("r4", C + l); adr("r0", x); o(f" str r0, [r4, #{w}]"); arch[l + w] = x
    elif k < 0.40:
        adr("r4", C + l); o(f" ldr r0, [r4, #{w}]"); ck(arch[l + w])
    elif k < 0.55:                             # clean, or clean and invalidate; memory has it all
        pre(l, l + w); op("r4", R.choice(("c10, 1", "c14, 1")))
        if R.random() < 0.3: op("r4", R.choice(("c10, 1", "c14, 1")))
        gap(); drain(); o(" ldr r0, [r8]"); sync(l); ck(mem[l + w]); o(f" ldr r0, [r4, #{w}]"); ck(arch[l + w])
    elif k < 0.72:                             # memory changed behind the line
        pre(l, l + w); adr("r3", x); op("r4", R.choice(("c10, 1", "c14, 1"))); drain(); sync(l)
        if R.random() < 0.7: o(f" ldr r0, [r4, #{4 * R.randrange(8)}]")      # present, clean
        o(" str r3, [r8]"); drain(); op("r4", R.choice(("c6, 1", "c6, 1", "c14, 1"))); gap()
        o(f" ldr r0, [r4, #{w}]"); arch[l + w] = mem[l + w] = x; ck(x)
    elif k < 0.80:                             # a dirty line invalidated: its stores are lost
        pre(l); adr("r3", x); op("r4", "c10, 1"); sync(l); o(f" ldr r0, [r4]"); ck(arch[l])
        for _ in range(R.randint(1, 3)): o(f" str r3, [r4, #{4 * R.randrange(8)}]")
        op("r4", "c6, 1"); gap(); o(f" ldmia r4, {{r6, r7, r8, r9}}\n ldr r0, [r4, #{w}]"); ck(arch[l + w]); o(" mov r0, r7"); ck(arch[l + 4])
    elif k < 0.88:                             # by set and way: the whole set
        s = l & 0x3E0; adr("r4", s); adr("r8", U + l + w)
        for y in range(4): op("r4", "c14, 2"); o(" add r4, r4, #0x40000000")
        for m in LN:
            if m & 0x3E0 == s: sync(m)
        drain(); o(" ldr r0, [r8]"); ck(mem[l + w])
    else:                                      # code rewritten and called
        f = F + 32 * R.randrange(4) + R.choice((0, 0, 0x400)); i = R.randrange(256)
        adr("r4", f); adr("r0", 0xE3A00000 | i); adr("r1", 0xE12FFF1E); o(" str r0, [r4]\n str r1, [r4, #4]"); op("r4", "c10, 1"); drain(); op("r4", "c5, 1"); gap(); o(" blx r4"); ck(i)
        if R.random() < 0.5: o(" blx r4"); ck(i)
    if n % 12 == 11: o(" b 2f\n .ltorg\n2:")
for l in LN: adr("r4", C + l); op("r4", "c14, 1")
drain()
for a in sorted(arch): adr("r4", U + a); o(" ldr r0, [r4]"); ck(arch[a]); o(" b 2f\n .ltorg\n2:" if a % 32 == 28 else "")
o(" ldr r1, =0x0F000000\n str r12, [r1]\n1: b 1b\n .ltorg")
