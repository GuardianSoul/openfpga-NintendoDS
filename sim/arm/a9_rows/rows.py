#!/usr/bin/env python3
"""ARM9 time per memory operation in tb_arm against the DS (hwref runs 4, 22, 35, 40; ARM9 clocks).
rows.py SIM[=label] ... [-- plusargs]   (SIM: a tb_arm binary, e.g. build/cyc_lockstep/rdp/obj/Vtb_arm)
The bench's bus has one latency for every target (+blat), so this checks the pacing, not the core's own speed."""
import os, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
W = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
O = W + "/build/a9_rows"
M, U, V, P, OA, IO, D = 0x02020000, 0x02012000, 0x06820000, 0x05024000, 0x07024000, 0x04024000, 0x0B001000
ROWS = [("LDRDTCM", 0, D, 64, 1.08), ("LDM8DTCM", 3, D, 16, 8.32), ("LDRHIT", 0, M, 64, 1.08), ("LDM8HIT", 3, M, 16, 8.32),
        ("STM8HIT", 4, M, 16, 8.38), ("STRHIT", 1, M, 64, 2.06), ("LDRMISS", 5, M, 64, 46), ("STRMISS", 6, M, 64, 18), ("LDRUNC", 0, U, 64, 18.06),
        ("STRUNC", 1, U, 64, 18), ("LDM8UNC", 3, U, 16, 46.25), ("LDM8UNC+8", 13, U, 16, 46.25), ("LDM4UNC", 10, U, 16, 30.25),
        ("LDM2UNC", 11, U, 16, 24.0), ("LDRVRAM", 0, V, 64, 10.06), ("STRVRAM", 1, V, 64, 10.06), ("STRHVRAM", 2, V, 64, 8.06),
        ("STRVRAM+4NOP", 12, V, 32, 14), ("LDM8V", 3, V, 16, 38.2), ("LDM8V+8", 13, V, 16, 38.2), ("LDM8O", 3, OA, 16, 22.2), ("LDRPAL", 0, P, 64, 11.42), ("STRPAL", 1, P, 64, 11.4), ("LDROAM", 0, OA, 64, 8.06),
        ("STRIO", 1, IO, 64, 8.06), ("STRGX", 1, 0x04000400, 64, 8.0), ("STRLDR", 7, M, 64, 66), ("IFWARM", 8, M, 1024, 4.16), ("IFCOLD", 9, M, 1024, 5.76)]


def img(row, base, n):
    f = f"{O}/r{row}_{base:x}_{n}"
    if not os.path.exists(f + ".hex") or os.path.getmtime(f + ".hex") < os.path.getmtime(W + "/sim/arm/a9_rows/rows.s"):
        run = lambda *c: subprocess.run(c, check=True, cwd=W)
        run("clang", "--target=armv5te-none-eabi", "-c", f"-Wa,-defsym,ROW={row}", f"-Wa,-defsym,BASE={base}", f"-Wa,-defsym,N={n}",
            "sim/arm/a9_rows/rows.s", "-o", f + ".o")
        run("ld.lld", "--image-base=0", "-Ttext=0x02000000", "--entry=_start", f + ".o", "-o", f + ".elf")
        run("llvm-objcopy", "-O", "binary", f + ".elf", f + ".bin")
        run("python3", "sim/arm/tools/mkhex.py", f + ".hex", f + ".bin@0x02000000")
    return f + ".hex"


def cyc(sim, h, plus):
    r = subprocess.run([sim, "+img0=" + h, "+pc0=02000000", "+run=1", *plus], capture_output=True, text=True).stdout
    assert "TEST PASSED" in r, r[-400:]
    return int(next(l for l in r.splitlines() if "cycles=" in l).split("cycles=")[1].split()[0])


def main():
    a = sys.argv[1:]
    plus = a[a.index("--") + 1:] if "--" in a else ["+blat=7"]
    sims = [x.split("=") for x in (a[:a.index("--")] if "--" in a else a)]
    os.makedirs(O, exist_ok=True)
    n1, n2 = 3, 7
    jobs = [(s[0], img(r[1], r[2], n), plus) for r in ROWS for n in (n1, n2) for s in sims]
    while os.getloadavg()[0] >= 28:         # (the Desktop's limit for simulations)
        time.sleep(5)
    with ThreadPoolExecutor(2) as ex:
        c = list(ex.map(lambda j: cyc(*j), jobs))
    print(f"{'row':14s} {'DS':>6s} " + " ".join(f"{s[-1][-12:]:>14s}" for s in sims))
    k = len(sims)
    for i, r in enumerate(ROWS):
        out = f"{r[0]:14s} {r[4]:6.2f} "
        for j in range(k):
            v = (c[2 * k * i + k + j] - c[2 * k * i + j]) / ((n2 - n1) * r[3])
            out += f" {v:7.2f} {v / r[4]:5.2f}x"
        print(out)


main()
