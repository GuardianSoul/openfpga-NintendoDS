#!/usr/bin/env python3
"""ARM9 cache operations (R431, dsunits cmo_*) against the DS, ARM9 clocks a body, and whether dirty data reaches main RAM.
cmo.py SIM[=label] ... [-- plusargs]   (SIM: a tb_arm binary, or a a9fab.sh build's Vtb_dma_engine for the real way to main RAM)"""
import os, subprocess, sys
W = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
O = W + "/build/a9_rows"
ROWS = [("nop", 0, 0, 2), ("load_clean", 10, 1, 2), ("load_absent", 10, 0, 46), ("flush_absent", 1, 0, 7), ("flush_same_absent", 6, 0, 6), ("flush_clean", 1, 1, 7), ("flush_dirty1", 1, 2, 30),
        ("flush_dirty1 upper", 1, 5, 30), ("flush_dirty2", 1, 3, 46), ("flush_drain_dirty2", 9, 3, 48), ("clean_absent", 2, 0, 7), ("clean_clean", 2, 1, 7), ("clean_dirty1", 2, 2, None), ("clean_dirty2", 2, 3, None),
        ("inval_absent", 3, 0, 6), ("inval_clean", 3, 1, 6), ("setway_invalid", 4, 0, 7), ("setway_clean", 4, 1, 7), ("setway_dirty2", 4, 3, 46), ("icinv_absent", 5, 0, 6), ("icinv_present", 5, 4, 6),
        ("drain_empty", 7, 0, 4), ("loop_absent", 8, 0, 11), ("loop_clean", 8, 1, 11), ("loop_dirty2", 8, 3, 46)]


def img(op, st, n, chk):
    f = f"{O}/cmo{op}_{st}_{n}_{chk}"
    run = lambda *c: subprocess.run(c, check=True, cwd=W)
    lines = 128 if op == 4 else 64
    run("clang", "--target=armv5te-none-eabi", "-c", *(f"-Wa,-defsym,{k}={v}" for k, v in dict(OP=op, ST=st, N=n, CHK=chk, LINES=lines).items()), "sim/arm/a9_rows/cmo.s", "-o", f + ".o")
    run("ld.lld", "--image-base=0", "-Ttext=0x02000000", "--entry=_start", f + ".o", "-o", f + ".elf")
    run("llvm-objcopy", "-O", "binary", f + ".elf", f + ".bin")
    run("python3", "sim/arm/tools/mkhex.py", f + ".hex", f + ".bin@0x02000000")
    return f + ".hex"


def cyc(sim, h, plus):
    if sim.endswith("Vtb_dma_engine"):
        r = subprocess.run([sim, "+img9=" + h, "+nodma", "+quiet", *plus], capture_output=True, text=True).stdout
        ok, c = "errors=0" in r and " result=00000000" in r, "clocks="
    else:
        r = subprocess.run([sim, "+img0=" + h, "+pc0=02000000", "+run=1", *plus], capture_output=True, text=True).stdout
        ok, c = "TEST PASSED" in r, "cycles="
    return ok and "rror:" not in r, int(r.split(c)[1].split()[0]) if c in r else -1


a = sys.argv[1:]
plus = a[a.index("--") + 1:] if "--" in a else []
sims = [x.split("=") for x in (a[:a.index("--")] if "--" in a else a)]
os.makedirs(O, exist_ok=True)
bad = 0
print(f"{'':20s} {'DS':>4s} " + " ".join(f"{s[-1][-14:]:>14s}" for s in sims))
for name, op, st, ds in ROWS:
    n1, n2 = (8, 32) if op == 4 else (16, 64)
    h = [img(op, st, n, 0) for n in (n1, n2)]
    c = img(op, st, n2, 1) if st in (2, 3, 5) and op != 4 else None
    out = f"{name:20s} {ds if ds else '-':>4} "
    for s in sims:
        x, y = cyc(s[0], h[0], plus), cyc(s[0], h[1], plus)
        v = (y[1] - x[1]) / (n2 - n1)
        k = x[0] and y[0] and (not c or cyc(s[0], c, plus)[0])
        bad += not k
        out += f" {v:7.2f} {v / ds if ds else 0:5.2f}{'' if k else ' WRONG DATA OR FAILED'}"
    print(out, flush=True)
print("failed" if bad else "all runs right"); sys.exit(bad != 0)
