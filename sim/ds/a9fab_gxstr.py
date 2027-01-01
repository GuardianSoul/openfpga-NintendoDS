#!/usr/bin/env python3
"""dsunits' gxstr and math rows against the DS (tools/hwref/results/ds-20261222-dsunits) on builds of sim/ds/a9fab.sh made with MATH=1 or 3:
a9fab_gxstr.py NAME...  The kernels (sim/arm/a9_rows/rows.s, ROW 87 to 93) run from the ITCM as the probe's do. gxstr: system cycles a store,
the DS's x100_per_store; math: the NOPs after which the unit is ready every time (and the first with which it ever is, if that differs)."""
import os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
W = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
O = W + "/build/a9fab/gxs"; os.makedirs(O, exist_ok=True)
NN = (0, 1, 2, 4, 8, 16)
STR = [(p, a, i, n, d) for p, a in (("port440", 0x04000440), ("fifo_nop", 0x04000400), ("bg0hofs", 0x04000010), ("ie", 0x04000210)) for i, (n, d) in enumerate(zip(NN, (4, 4, 5, 6, 8, 12)))]
F = 0xFFFFFFFF
MATH = [("div32_small", 0, 0, 7, 3), ("div32_big", 0, 0, 0x7FFFFFFF, 1), ("div32_neg", 0, 0, -100000 & (F << 32 | F), 7), ("div32_by0", 0, 0, 5, 0), ("div32_ovf", 0, 0, 0x80000000, F), ("div64_32_small", 0, 1, 7, 3),
        ("div64_32_big", 0, 1, 0x7FFFFFFFFFFFFFFF, 1), ("div64_32_by0", 0, 1, 5, 0), ("div64_64_small", 0, 2, 7, 3), ("div64_64_big", 0, 2, 0x7FFFFFFFFFFFFFFF, 3), ("div64_64_bigden", 0, 2, 0x7FFFFFFFFFFFFFFF, 0x100000001),
        ("div64_64_by0", 0, 2, 5, 0), ("sqrt32_small", 1, 0, 4, 0), ("sqrt32_big", 1, 0, F, 0), ("sqrt32_zero", 1, 0, 0, 0), ("sqrt64_small", 1, 1, 4, 0), ("sqrt64_big", 1, 1, F << 32 | F, 0)]


def img(f, row, base, n, **sym):
    f = f"{O}/{f}"; run = lambda *c: subprocess.run(c, check=True, cwd=W)
    d = dict(ROW=row, BASE=base, N=n, ITC=1, **sym)
    run("clang", "--target=armv5te-none-eabi", "-c", *[f"-Wa,-defsym,{k}={v}" for k, v in d.items()], "sim/arm/a9_rows/rows.s", "-o", f + ".o")
    run("ld.lld", "--image-base=0", "-Ttext=0x02000000", "--entry=_start", f + ".o", "-o", f + ".elf")
    run("llvm-objcopy", "-O", "binary", f + ".elf", f + ".bin")
    run("python3", "sim/arm/tools/mkhex.py", f + ".hex", f + ".bin@0x02000000")
    return f + ".hex"


def go(name, h):
    try: r = subprocess.run([f"{W}/build/a9fab/{name}/Vtb_dma_engine", "+img9=" + h, "+nodma", "+quiet"], capture_output=True, text=True, timeout=60).stdout
    except subprocess.TimeoutExpired: return None
    if "clocks=" not in r or "errors=0" not in r or "rror:" in r or "%Error" in r: return None
    return int(r.split("clocks=")[1].split()[0]), int(r.split("result=")[1].split()[0], 16)


names = sys.argv[1:]
with ThreadPoolExecutor(int(os.environ.get("J", 6))) as ex:
    ok = {n: 0 for n in names}
    hs = [[img(f"s{p}{i}_{n}", 87 + i, a, n) for n in (3, 7)] for p, a, i, _, _ in STR]
    rs = {n: list(ex.map(lambda h: [go(n, x) for x in h], hs)) for n in names}
    print(f"{'gxstr':18s} {'DS':>6s} " + " ".join(f"{n[-12:]:>12s}" for n in names))
    for k, (p, a, i, nn, d) in enumerate(STR):
        o = f"{p + ', ' + str(nn) + ' NOP':18s} {d:6.2f} "
        for n in names:
            q = rs[n][k]
            if None in q: o += "         FAIL"; continue
            v = ((q[1][0] - q[0][0]) / 4 - 4) / 32 / 2; ok[n] += abs(v - d) < 0.02; o += f" {v:12.2f}"
        print(o, flush=True)
    print("on the DS's: " + ", ".join(f"{n} {ok[n]} of {len(STR)}" for n in names))
    hs = [img(f"m_{n}", 94, 0x04000440, n) for n in (3, 7)]
    print(f"{'STM of 4, port440':18s} {'none':>6s} " + " ".join(f"{((q[1][0] - q[0][0]) / 4 - 4) / 32 / 2:12.2f}" for q in ([go(n, h) for h in hs] for n in names)))
    hs = [img(c, 93, 0x040002B0 if q else 0x04000280, 1, MODE=m, NLO=a & F, NHI=a >> 32 & F, DLO=b & F, DHI=b >> 32) for c, q, m, a, b in MATH]
    rs = {n: list(ex.map(lambda h: go(n, h), hs)) for n in names}; ok = {n: 0 for n in names}
    print(f"{'math (NOPs)':18s} {'DS':>6s} " + " ".join(f"{n[-12:]:>12s}" for n in names))
    for k, (c, q, m, a, b) in enumerate(MATH):
        d = 17 if q else 59 if m else 27; o = f"{c:18s} {d:6d} "
        for n in names:
            r = rs[n][k]
            if r is None: o += "         FAIL"; continue
            f, y, l = r[1] & 255, r[1] >> 8 & 255, r[1] >> 16; ok[n] += f == y == d and l == 0
            o += f" {str(f) + ('' if f == y else '/' + str(y)) + (' late ' + str(l) if l else ''):>12s}"
        print(o, flush=True)
    print("on the DS's: " + ", ".join(f"{n} {ok[n]} of {len(MATH)}" for n in names))
