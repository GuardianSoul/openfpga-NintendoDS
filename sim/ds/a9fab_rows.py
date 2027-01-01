#!/usr/bin/env python3
"""ARM9 time per load and store on the real nds_fabric and nds_vram (sim/ds/a9fab.sh builds) against the DS: system cycles.
a9fab_rows.py NAME...  (NAME: a build of a9fab.sh). DS: memtime and cputime (docs/ds-rules.md R84-R87, R90, R93, R308); '-': not measured.
A row's time is the difference of two runs with 3 and 7 passes; nothing runs beside it."""
import os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
W = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
O = W + "/build/a9fab/rows"
V, P, OA, IO, M, U, GX = 0x06820000, 0x05024000, 0x07024000, 0x04000240, 0x02020000, 0x02012000, 0x04000440
T = [("VRAM", V, (5.03, 4.03, 19.13, 5.03, 4.03, 19.13)), ("palette", P, (5.71, 4.03, 19.13, 5.70, 4.03, 21.20)), ("OAM", OA, (4.03, 4.03, 11.13, 4.03, 4.03, 11.13))]
K = [("LDR", 0, 64), ("LDRH", 14, 64), ("LDM8", 3, 16), ("STR", 1, 64), ("STRH", 2, 64), ("STM8", 15, 16)]
ROWS = [(f"{n} {k[0]}", k[1], b, k[2], d) for n, b, ds in T for k, d in zip(K, ds)]
ROWS += [("VRAM STR + 4 NOP", 12, V, 32, 7.03), ("VRAM STRH + 4 NOP", 17, V, 32, None), ("VRAM STM2", 16, V, 16, None), ("OAM STM2", 16, OA, 16, None), ("I/O STR", 1, IO, 64, 4.03),
         ("GX port STR", 1, GX, 64, None), ("main hit LDR", 0, M, 64, 0.54), ("main hit STR", 1, M, 64, 1.03), ("main miss LDR", 5, M, 64, 23.0), ("main miss STR", 6, M, 64, 9.0), ("I-cache cold, NOP", 9, M, 1024, 2.88), ("main uncached LDR", 0, U, 64, 9.03),
         ("main uncached STR", 1, U, 64, 9.0), ("main uncached LDM8", 3, U, 16, 23.13),
         ("main uncached LDRH", 14, U, 64, 8.03), ("main uncached STRH", 2, U, 64, 8.0), ("main uncached STM8", 15, U, 16, 23.0), ("main uncached STM2", 16, U, 16, None), ("main miss LDM8", 18, M, 16, 23.13), ("main miss STM8", 19, M, 16, 23.0), ("main miss STM2", 20, M, 32, None),
         ("main unc. LDR, new line", 30, U, 64, 9.03), ("main unc. LDRH, new line", 31, U, 64, 8.03), ("VRAM STRH, next to next", 32, V, 64, 4.03), ("main unc. STR, new line", 6, U, 64, 9.0), ("main STR LDR, unc.", 7, U, 64, 18.05), ("main STR LDR, miss", 7, M, 64, None), ("GX port STM8", 15, GX, 16, None)]
ROWS += [("busload miss loop", 86, M, 64, 23.01)]     # (47,123 / 2,048; dsunits cpu_snd0_miss1024 23,571 / 1,024: 23.02)
IT = 0x01004000
ROWS += [("ITCM LDR", 100, IT, 64, 1.04), ("ITCM LDRH", 114, IT, 64, 1.04), ("ITCM LDM8", 103, IT, 16, 5.16), ("ITCM STR", 101, IT, 64, 1.04), ("ITCM STRH", 102, IT, 64, 1.04), ("ITCM STM8", 115, IT, 16, 5.16), ("I-cache off, NOP", 208, M, 1024, 9.00), ("NOP, ITCM code", 108, M, 1024, 0.50), ("VRAM LDR, ITCM code", 100, V, 64, 5.03), ("VRAM LDRH, ITCM code", 114, V, 64, 4.03), ("VRAM LDM8, ITCM code", 103, V, 16, 19.13), ("VRAM STM8, ITCM code", 115, V, 16, 19.13), ("OAM LDM8, ITCM code", 103, OA, 16, 11.13), ("OAM STM8, ITCM code", 115, OA, 16, 11.13), ("palette STM8, ITCM code", 115, P, 16, 21.2), ("palette LDM8, ITCM code", 103, P, 16, 19.13),
         ("hit LDM8, ITCM code", 103, M, 16, 4.16), ("hit STM8, ITCM code", 104, M, 16, 4.19), ("hit STR, ITCM code", 101, M, 64, 1.03), ("hit STRH", 2, M, 64, 1.03)]


def img(row, base, n):
    itc, row = row // 100, row % 100     # 100 +: the kernel runs in the ITCM, 200 +: from uncached main RAM
    f = f"{O}/r{row}{' iu'[itc].strip()}_{base:x}_{n}"
    run = lambda *c: subprocess.run(c, check=True, cwd=W)
    run("clang", "--target=armv5te-none-eabi", "-c", f"-Wa,-defsym,ROW={row}", f"-Wa,-defsym,BASE={base}", f"-Wa,-defsym,N={n}", *([f"-Wa,-defsym,ITC={itc}"] if itc else []), "sim/arm/a9_rows/rows.s", "-o", f + ".o")
    run("ld.lld", "--image-base=0", "-Ttext=0x02000000", "--entry=_start", f + ".o", "-o", f + ".elf")
    run("llvm-objcopy", "-O", "binary", f + ".elf", f + ".bin")
    run("python3", "sim/arm/tools/mkhex.py", f + ".hex", f + ".bin@0x02000000")
    return f + ".hex"


def cyc(name, h):
    r = subprocess.run([f"{W}/build/a9fab/{name}/Vtb_dma_engine", "+img9=" + h, "+nodma", "+quiet", *os.environ.get("PLUS", "").split(), *(["+bga"] if "_6000" in h else [])], capture_output=True, text=True, timeout=8).stdout
    assert "clocks=" in r and "errors=0" in r and "rror:" not in r and "%Error" not in r, (name, h, r[-600:])
    return int(r.split("clocks=")[1].split()[0])


DT = 0x0B000100           # (the clocks a piece takes: the ARM946E-S TRM's counts in system cycles; "loop pass": the DS's own, cacheorg 32 lines)
ROWS += [(f"{n}{c}", b + k, DT, 16, d) for c, b in (("", 0), (", ITCM", 100)) for n, k, d in (("skipped LDR", 40, .5), ("skipped LDRH", 41, .5), ("skipped STR", 42, .5), ("skipped ADD", 43, .5), ("LDR wb, B", 44, 2),
         ("CMP, B", 45, 2), ("LDR, LDR through it", 46, 2.5), ("loop pass", 47, 8.5), ("LDR wb", 48, .5), ("loop, no skips", 49, 7))]
# cacheorg's own passes, round robin, from the ITCM: 128 lines (all miss) and 32 (all hit)
ROWS += [("line loop, D misses", 170, DT, 16, 26.02), ("line loop, D hits", 172, DT, 16, 8.65), ("line loop, I misses", 171, DT, 16, 32.02), ("line loop, I hits", 173, DT, 16, 10.15)]
# skipped instructions (their condition fails): a clock each by the TRM
ROWS += [(f"skip {n}", k, DT, 16, d) for n, k, d in (("LDR+use", 50, 1), ("LDRH+use", 51, 1), ("LDM8", 52, 0.5), ("STM8", 53, 0.5), ("LDM8 with PC", 54, 0.5), ("LDR PC", 55, 0.5), ("MUL", 56, 0.5), ("MUL+use", 57, 1), ("SMULL", 58, 0.5), ("SWP", 59, 0.5), ("BX", 60, 0.5), ("LDRD", 61, 0.5), ("MSR", 62, 0.5), ("MOVS by reg", 63, 0.5), ("CMP LDR+use", 64, 1.5), ("LDM2 wb", 65, 0.5), ("MCR", 66, 0.5), ("STR, LDR", 67, 1), ("BLX", 68, 0.5))]
if os.environ.get("ONLY"): ROWS = [r for r in ROWS if os.environ["ONLY"] in r[0]]     # ONLY=text: the rows with it in their name
os.makedirs(O, exist_ok=True)
NP = [int(x) for x in os.environ.get("NP", "3,7").split(",")]      # NP: the passes of the two runs (long ones fill the VRAM write FIFO)
im = [[img(r[1], r[2], n) for n in NP] for r in ROWS]
names = sys.argv[1:]
def one(j):
    try: return cyc(*j)
    except (AssertionError, subprocess.TimeoutExpired) as e: print("FAIL", *j, str(e)[-160:].replace("\n", " "), flush=True); return None


with ThreadPoolExecutor(int(os.environ.get("J", 2))) as ex:
    c = list(ex.map(one, [(n, h) for p in im for n in names for h in p]))
print(f"{'':20s} {'DS':>6s} " + " ".join(f"{n[-13:]:>13s}" for n in names))
for i, r in enumerate(ROWS):
    o = f"{r[0]:20s} " + (f"{r[4]:6.2f} " if r[4] else "     - ")
    for j in range(len(names)):
        q = 2 * (i * len(names) + j)
        if None in (c[q], c[q + 1]): o += "   FAIL       "; continue
        v = (c[q + 1] - c[q]) / ((NP[1] - NP[0]) * r[3]) / 2
        o += f" {v:6.2f} " + (f"{v / r[4]:5.2f}x" if r[4] else "      ")
    print(o)


# lat2d's own loops (docs/results/ds-probes-20261222), timed as there: idle (line 192 or 200) and with bank A, the palette or OAM on show from
# line 96 on. Loads: 64 passes less 16, from bus cycle 112 of the line, the mean of eight starts; the halfword loops: one pass of 256 from
# cycle 205 (the DS's ticks less the timer's 20), the mean of eight
def lat(name, k, b, h, layers, cyc0):
    def go(n, st, at):
        r = subprocess.run([f"{W}/build/a9fab/{name}/Vtb_dma_engine", "+img9=" + h[n], "+nodma", "+quiet", f"+vsat={at}", f"+vst={st}", f"+shown={layers}", *(["+bga"] if b == BG else [])], capture_output=True, text=True, timeout=20).stdout
        assert "clocks=" in r and "errors=0" in r and "rror:" not in r and "%Error" not in r, r[-600:]
        return int(r.split("clocks=")[1].split()[0]), int(r.split(" at=")[1].split()[0])
    v, one = [], k >= 84
    n1 = 1 if one else 16
    at = {80: 16, 81: 16, 82: 16, 83: 16, 84: 256, 85: 512}[k] + 1
    for i in range(8):
        t0 = go(n1, -1, at)[1]
        st = t0 - 2 * (cyc0 + 3 * i) if layers else -1          # (idle: no line starts, as in VBlank)
        c, t = go(n1, st, at)
        v.append((c - t) / 2 / 256 if one else (go(64, st, at)[0] - c) / 2 / (48 * 16))
    return sum(v) / len(v)


BG, PL, OB, LC = 0x06000100, 0x05000100, 0x07000100, 0x06820100
LAT = [("LDR, BG", 80, BG, 4, 5.125, 5.735), ("LDRH, BG", 81, BG, 4, 4.12, 4.38), ("LDM4, BG", 82, BG, 4, 11.12, 14.24), ("LDM8, BG", 83, BG, 4, 19.08, 27.2), ("LDR, LCDC", 80, LC, 4, 5.12, 5.125)] + \
      [(f"LDRH{s}, {n}", k, b, 1, d, e[n]) for n, b in (("BG", BG), ("palette", PL), ("OAM", OB)) for s, k, d, e in
       (("", 84, 8.0, {"BG": 8.0, "palette": 8.0, "OAM": 8.0}), (" STRH", 85, 11.0, {"BG": 11.80, "palette": 11.77, "OAM": 11.09}))]
if not os.environ.get("ONLY") or "lat2d" in os.environ["ONLY"]:
    print("lat2d" + " " * 15 + " DS idle " + " ".join(f"{n[-13:]:>13s}" for n in names) + "   DS shown " + " ".join(f"{n[-13:]:>13s}" for n in names))
    for n, k, b, l, d, e in LAT:
        h = {q: img(k, b, q) for q in ((1,) if k >= 84 else (16, 64))}
        o = f"{n:20s} "
        for ly, x in ((0, d), (l, e)):
            with ThreadPoolExecutor(int(os.environ.get("J", 2))) as ex: c = list(ex.map(lambda m: lat(m, k, b, h, ly, 205 if k >= 84 else 112), names))
            o += f"{x:7.2f}  " + "".join(f"{v:7.2f} {v / x:5.2f}x" for v in c) + "   "
        print(o, flush=True)
