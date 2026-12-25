#!/usr/bin/env python3
"""gen_mulhi.py FIRST [SEED] > x.s: every long multiply right behind FIRST (one instruction, most into RdHi), 12 value sets each, low
word, high word and the S form's N and Z against Python's 64-bit result. Exit code: a bit per multiply of SECOND that was wrong once.
Rule R419 (the hi uop waits behind the lo one). mulhi_wait.sh runs all of them. `gen_mulhi.py` alone: the names."""
import random, sys
M32 = 0xFFFFFFFF
sx = lambda v, n: (v & ((1 << n) - 1)) - ((v >> (n - 1) & 1) << n)
h = lambda v: sx(v, 16)
# name: (instruction, its value from the memory word w and r6 = a, r7 = b, r9 = c; None: it does not write RdHi)
FIRST = {
    "none":       ("nop", None),
    "ldr":        ("ldr r1, [r10]", lambda w, a, b, c, hi: w),
    "ldrh":       ("ldrh r1, [r10]", lambda w, a, b, c, hi: w & 0xFFFF),
    "ldrsh":      ("ldrsh r1, [r10]", lambda w, a, b, c, hi: h(w)),
    "ldrb":       ("ldrb r1, [r10]", lambda w, a, b, c, hi: w & 0xFF),
    "ldrsb":      ("ldrsb r1, [r10]", lambda w, a, b, c, hi: sx(w, 8)),
    "mov":        ("mov r1, r6", lambda w, a, b, c, hi: a),
    "mul":        ("mul r1, r6, r7", lambda w, a, b, c, hi: a * b),
    "muls":       ("muls r1, r6, r7", lambda w, a, b, c, hi: a * b),
    "mla":        ("mla r1, r6, r7, r9", lambda w, a, b, c, hi: a * b + c),
    "smulbb":     ("smulbb r1, r6, r7", lambda w, a, b, c, hi: h(a) * h(b)),
    "smlabb":     ("smlabb r1, r6, r7, r9", lambda w, a, b, c, hi: h(a) * h(b) + sx(c, 32)),
    "smulwb":     ("smulwb r1, r6, r7", lambda w, a, b, c, hi: (sx(a, 32) * h(b)) >> 16),
    "smlawb":     ("smlawb r1, r6, r7, r9", lambda w, a, b, c, hi: ((sx(a, 32) * h(b)) >> 16) + sx(c, 32)),
    "umull_hi":   ("umull r12, r1, r6, r7", lambda w, a, b, c, hi: (a * b) >> 32),
    "smull_hi":   ("smull r12, r1, r6, r7", lambda w, a, b, c, hi: (sx(a, 32) * sx(b, 32)) >> 32),
    "smlalbb_hi": ("smlalbb r12, r1, r6, r7", lambda w, a, b, c, hi: ((hi << 32 | w) + h(a) * h(b)) >> 32),
    "umlal_hi":   ("umlal r12, r1, r6, r7", lambda w, a, b, c, hi: ((hi << 32 | w) + a * b) >> 32),
    "smulbb_oth": ("smulbb r12, r6, r7", None),
    "smlabb_oth": ("smlabb r12, r6, r7, r9", None),
    "smlawb_oth": ("smlawb r12, r6, r7, r9", None),
    "muls_oth":   ("muls r12, r6, r7", None),
    "ldrh_oth":   ("ldrh r12, [r10]", None),
}
SECOND = ["umull", "smull", "umlal", "smlal", "umulls", "smulls", "umlals", "smlals", "smlalbb"]
if len(sys.argv) < 2: print(" ".join(FIRST)); print(" ".join(SECOND)); sys.exit()
name = sys.argv[1]; R = random.Random(name + (sys.argv[2] if len(sys.argv) > 2 else "1")); ins, fn = FIRST[name]; o = print
val = lambda: R.choice((0, 1, M32, 0x80000000, 0x7FFFFFFF, 0xFFFF, 0x10000)) if R.random() < 0.25 else R.getrandbits(32)
P = " b 2f\n nop\n nop\n nop\n nop\n .ltorg\n2:"
o(f".syntax unified\n.arm\n.include \"cp15.inc\"\n.global _start\n_start:\n msr cpsr_c, #0xD3\n CP15_REGIONS\n CP15_ENABLE\n mov r11, #0\n ldr r10, =0x02020800\n mov r8, #2\n{P}\n9:")
for k in range(12):
    for j, s in enumerate(SECOND):
        w, a, b, c, m, n, lo, hi, old = (val() for _ in range(9)); old |= 0x100; ah = fn(w, a, b, c, hi) & M32 if fn else hi
        # the accumulator registers' last long multiply: a high word of its own (old), which must not come back
        o(f" ldr r0, =0x1111\n ldr r1, ={old}\n mov r2, #1\n mov r3, #1\n umlal r0, r1, r2, r3")
        for r, v in ((12, w), (6, a), (7, b), (9, c), (2, m), (3, n), (0, lo), (1, hi)): o(f" ldr r{r}, ={v}" + ("\n str r12, [r10]" if r == 12 else ""))
        o(f"{P}\n nop\n {ins}\n {s} r0, r1, r2, r3\n mrs r12, cpsr")
        base = s.rstrip("s") if s != "smlalbb" else s
        p = h(m) * h(n) if s == "smlalbb" else sx(m, 32) * sx(n, 32) if base[0] == "s" else m * n
        if "mlal" in s: p += ah << 32 | lo
        p &= (1 << 64) - 1; f = (p >> 63) << 31 | (p == 0) << 30
        o(f" ldr r4, ={p & M32}\n ldr r5, ={p >> 32}\n cmp r0, r4\n cmpeq r1, r5")
        if s != base: o(f" andeq r12, r12, #0xC0000000\n ldreq r4, ={f}\n cmpeq r12, r4")
        o(f" orrne r11, r11, #{1 << j}\n{P}")
o(" subs r8, r8, #1\n beq 1f\n ldr pc, =9b\n1: ldr r1, =0x0F000000\n str r11, [r1]\n3: b 3b\n nop\n nop\n nop\n nop\n .ltorg")
