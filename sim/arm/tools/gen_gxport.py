#!/usr/bin/env python3
# gen_gxport.py SEED: random stores (word, half, byte, STM) around the geometry ports 0x04000400-0x040005FF and to addresses that
# differ from them in one bit, loads between them: arm9_mem's b_gx check (nds_fabric FQ3) looks at every bus write.
import random, sys
r = random.Random(int(sys.argv[1]))
print(".syntax unified\n.arm\n.global _start\n_start:\n    msr cpsr_c, #0xD3\n    mov r4, #0")
for i in range(160):
    a = 0x04000400 | r.randrange(0, 0x1E0) & ~3
    k = r.randrange(4)
    if k == 1: a ^= 1 << r.randrange(9, 24)
    elif k == 2: a = r.choice([0x040003FC, 0x04000600, 0x04000208, 0x02300400, 0x02300000 + r.randrange(0, 0x1000) & ~3])
    print(f"    ldr r1, ={a:#010x}\n    ldr r2, ={r.getrandbits(32):#010x}\n    eor r3, r2, #{r.randrange(256)}")
    k = r.randrange(5)
    print(["    str r2, [r1]", "    strh r2, [r1]", "    strb r2, [r1, #1]", "    stmia r1, {r2, r3}", "    str r2, [r1]\n    str r3, [r1, #4]"][k])
    if r.randrange(3) == 0: print(f"    ldr r5, ={0x02300000 + r.randrange(0, 0x1000) & ~3:#010x}\n    ldr r5, [r5]\n    add r4, r4, r3")
    if i % 40 == 39: print(f"    b 1f\n    .ltorg\n1:")
print("    mov r0, r4\n    ldr r1, =0x0F000000\n    str r0, [r1]\n2:  b 2b\n    .ltorg")
