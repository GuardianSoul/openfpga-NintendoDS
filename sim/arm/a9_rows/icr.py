#!/usr/bin/env python3
"""arm9_mem ICR: a word of code from main RAM by the regions' code cache bits, ARM9 clocks (icr.s). icr.py REF NEW [-- plusargs] (tb_arm binaries).
A DS: 18.0 uncached (memtime main_icache_off, 9.00 system cycles). NEW must have the case's kind, REF caches in every case and reads the register as 0"""
import os, subprocess, sys
W = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
O = W + "/build/a9_rows"
CASES = [("region 1, its bit", 1), ("region 1's bit off", 0), ("all bits off", 1), ("region 2 over it, off", 0), ("region 2 over it, on", 1), ("1 MB region off", 1), ("no region covers it", 1), ("on, off, on", 1)]
a = sys.argv[1:]; plus = a[a.index("--") + 1:] if "--" in a else ["+blat=7"]
os.makedirs(O, exist_ok=True); bad = 0


def cyc(sim, case, n):
    f = f"{O}/icr{case}_{n}"
    run = lambda *c: subprocess.run(c, check=True, cwd=W)
    run("clang", "--target=armv5te-none-eabi", "-c", f"-Wa,-defsym,CASE={case}", f"-Wa,-defsym,N={n}", "sim/arm/a9_rows/icr.s", "-o", f + ".o")
    run("ld.lld", "--image-base=0", "-Ttext=0x02000000", "--entry=_start", f + ".o", "-o", f + ".elf")
    run("llvm-objcopy", "-O", "binary", f + ".elf", f + ".bin")
    run("python3", "sim/arm/tools/mkhex.py", f + ".hex", f + ".bin@0x02000000")
    r = subprocess.run([sim, "+img0=" + f + ".hex", "+pc0=02000000", "+run=1", *plus], capture_output=True, text=True).stdout
    return "TEST PASSED" in r and "rror:" not in r, int(r.split("cycles=")[1].split()[0]) if "cycles=" in r else -1


for c, (name, cached) in enumerate(CASES):
    out = f"{name:24s}"
    for k, sim in enumerate(a[:2]):
        (o1, x), (o2, y) = cyc(sim, c, 2), cyc(sim, c, 6)
        v = (y - x) / 4 / 256
        ok = (abs(v - 1) < 0.1 if cached else 17 < v < 19) and o1 and o2 if k else abs(v - 1) < 0.1
        bad += not ok
        out += f"  {v:6.2f}{'' if ok else ' WRONG'}{'' if o1 and o2 or not k else ' register or errors'}"
    print(out, flush=True)
print("WRONG" if bad else "as expected"); sys.exit(bad != 0)
