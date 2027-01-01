#!/usr/bin/env python3
"""Run the ARM pipeline test set (make test / make test-icarus)."""
import argparse
import os
import shlex
import subprocess
import sys
import time


def tests(b, assets):
    hooks = open(os.path.join(b, "armwrestler.hooks")).read().split()
    return [
        # name, plusargs, what it covers
        ("exc_dual", [f"+img0={b}/exc.hex", f"+img1={b}/exc.hex", "+pc0=0", "+pc1=0",
                      "+run=3"], "exceptions/IRQ, both contexts at once"),
        # IRQs on shifted-operand instructions (immediate shifts, RRX, register shifts, scaled-offset loads)
        ("irqsh_dual", [f"+img0={b}/irqsh.hex", f"+img1={b}/irqsh.hex", "+pc0=0", "+pc1=0", "+run=3"],
         "IRQs taken on shifted-operand instructions, both contexts (sim/arm/tools/gen_irqsh.py)"),
        ("irqsh9", [f"+img0={b}/irqsh9.hex", "+pc0=0", "+run=1"],
         "ARM9: the same plus MLA, STRD and a load of what it stored (gen_irqsh.py --v5)"),
        ("blirq9", [f"+img0={b}/blirq9.hex", "+pc0=02000000", "+run=1", "+maxcycles=200000"],
         "ARM9: IRQs between the halves of a Thumb BL / BLX and in the place of either (gen_blirq.py)"),
        ("hazard_dual", [f"+img0={b}/hazard0.hex", f"+img1={b}/hazard1.hex", "+pc0=02000000",
                         "+pc1=02000000", "+run=3"], "back-to-back dependencies, both contexts"),
        ("rockwrestler", [f"+img0={b}/rockwrestler.hex", "+pc0=02000000", "+run=1"],
         "ARM9 context: rockwrestler ARMv4 + ARMv5 CPU tests"),
        ("jsmolka_arm", [f"+img1={b}/jsmolka_arm.hex", "+pc1=0", "+run=2",
                         "+mode1=jsmolka"], "ARM7 context: jsmolka gba-tests arm"),
        ("jsmolka_thumb", [f"+img1={b}/jsmolka_thumb.hex", "+pc1=0", "+run=2",
                           "+mode1=jsmolka"], "ARM7 context: jsmolka gba-tests thumb"),
        ("armwrestler", [f"+img1={b}/armwrestler.hex", "+pc1=0", "+run=2",
                         "+mode1=armwrestler", *hooks], "ARM7 context: armwrestler ARM + Thumb"),
        ("dual", [f"+img0={b}/rockwrestler.hex", "+pc0=02000000",
                  f"+img1={b}/jsmolka_arm.hex", "+pc1=0", "+run=3", "+mode1=jsmolka"],
         "rockwrestler on ARM9 and jsmolka arm on ARM7, interleaved"),
        # branch prediction and Thumb BL in PD; the cycle limits sit between
        # the cycles with them (13,079 / 15,717) and without either
        # (13,879+ / 16,613+), so they also check that both work
        # arm7_ds (A7_DS, the DS's ARM7TDMI: no predictor) passes in 14,262: its own limit just above
        ("bpred7", [f"+img1={b}/bpred7.hex", "+pc1=02000000", "+run=2", "+maxcycles=13500", "+maxcycles_a7ds=14400"],
         "ARM7: branch predictor, Thumb BL pairs in PD (with a cycle limit)"),
        ("bpred9", [f"+img0={b}/bpred9.hex", "+pc0=02000000", "+run=1", "+maxcycles=16150"],
         "ARM9 cached: the same plus BLX both ways (with a cycle limit)"),
        ("halt7", [f"+img1={b}/halt.hex", "+pc1=02000000", "+run=2"],
         "ARM7 HALTCNT: no issue while halted, wake on IE & IF with IRQs masked"),
        # ARM9 memory system: caches, MPU, TCMs, CP15 (cp15.inc map)
        ("cache9", [f"+img0={b}/cache.hex", "+pc0=02000000", "+run=1"],
         "ARM9: write-back/through, clean, invalidate, eviction, SMC, MPU aborts, TCMs, WFI"),
        ("swflush9", [f"+img0={b}/swflush.hex", "+pc0=02000000", "+run=1"],
         "ARM9: DC_FlushAll reaches every dirty line of a cache with extra sets"),
        ("ldruse2_9", [f"+img0={b}/ldruse2.hex", "+pc0=02000000", "+run=1"],
         "ARM9: a use two instructions after an uncached load sees the loaded value"),
        ("adcstall9", [f"+img0={b}/adcstall.hex", "+pc0=02000000", "+run=1"],
         "ARM9: a flag-setting ADCS in E behind an uncached load stalling M takes its carry-in before the CPSR write"),
        ("evict9", [f"+img0={b}/evict.hex", "+pc0=02000000", "+run=1"],
         "ARM9: 10 KB of distinct words through the write-back cache, every dirty eviction checked via the alias"),
        ("evict9_slowbus", [f"+img0={b}/evict.hex", "+pc0=02000000", "+run=1", "+blat=9"],
         "evict9 with a 10-cycle bus"),
        ("hdirty9", [f"+img0={b}/hdirty.hex", "+pc0=02000000", "+run=1"],
         "ARM9 MEM1: a write-back writes only the dirty half-lines (a DMA into the clean half survives)"),
        ("hdirty9_slowbus", [f"+img0={b}/hdirty.hex", "+pc0=02000000", "+run=1", "+blat=9"],
         "hdirty9 with a 10-cycle bus"),
        ("hum9", [f"+img0={b}/hum.hex", "+pc0=02000000", "+run=1", "+blat=9"],
         "ARM9: loads right behind a D fill, to the set's evicted line (must wait) and to the filling line's words"),
        ("mrcuse9", [f"+img0={b}/mrcuse.hex", "+pc0=02000000", "+run=1"],
         "ARM9: the BIOS IRQ handler's MRC p15 c9 used at once behind an STMFD, then LDR pc through it"),
        ("blxs9", [f"+img0={b}/blxs.hex", "+pc0=02000000", "+run=1"],
         "ARM9: a Thumb BLX suffix on its own (as after an interrupt between the halves): ARM state, T clear"),
        ("tldm9", [f"+img0={b}/tldm.hex", "+pc0=02000000", "+run=1"],
         "ARM9: LDMIA with write-back, every low base and list, Thumb and ARM: the base in the list"),
        ("biosic9", [f"+img0={b}/biosic.hex", "+pc0=02000000", "+run=1"],
         "ARM9: the I-cache on BIOS lines (c2 I region 6, as HeartGold): cached, no alias with main RAM, invalidate, uncached mirror"),
        ("biosic9_slowbus", [f"+img0={b}/biosic.hex", "+pc0=02000000", "+run=1", "+blat=9"],
         "biosic9 with a 10-cycle bus"),
        ("dtcmcp9", [f"+img0={b}/dtcmcp.hex", "+pc0=02000000", "+run=1"],
         "ARM9: the state-import stub's table copy into the DTCM (subs/ldrge/strge/bgt, the last word)"),
        ("cache9_slowbus", [f"+img0={b}/cache.hex", "+pc0=02000000", "+run=1", "+blat=9"],
         "cache9 with a 10-cycle bus"),
        ("ldmunc9", [f"+img0={b}/ldmunc.hex", "+pc0=02000000", "+run=1", "+blat=7"],
         "ARM9: LDM from uncached main RAM, every start word and length; stores, loads and a device right behind it"),
        ("gsave9", [f"+img0={b}/gsave.hex", "+pc0=02000000", "+run=1", "+gsave=1"],
         "ARM9: byte loads from the GBA save area send the byte's address, every other read a word's"),
        ("lzcopy9", [f"+img0={b}/lzcopy.hex", "+pc0=02000000", "+run=1"],
         "ARM9: LZ-style backward byte copies in write-back memory vs an uncached reference"),
        ("lzcopy9_slowbus", [f"+img0={b}/lzcopy.hex", "+pc0=02000000", "+run=1", "+blat=9"],
         "lzcopy9 with a 10-cycle bus"),
        ("rockwrestler_c", [f"+img0={b}/rockwrestler_c.hex", "+pc0=02000000", "+run=1"],
         "rockwrestler on the ARM9 with caches, MPU and TCMs on"),
        ("hazard9_c", [f"+img0={b}/hazard_c.hex", "+pc0=02000000", "+run=1"],
         "hazard on the ARM9 with caches on"),
        ("jsmolka_thumb9_c", [f"+img0={b}/jsmolka_thumb9c.hex", "+pc0=0", "+run=1",
                              "+mode0=jsmolka"], "jsmolka thumb on the ARM9 with caches on"),
        ("stress_dual_c", [f"+img0={b}/stress_c.hex", "+pc0=02000000",
                           f"+img1={b}/stress1.hex", "+pc1=02000000", "+run=3"],
         "LDM/STM loops on both contexts at once (ARM9 cached)"),
        ("dual_c", [f"+img0={b}/rockwrestler_c.hex", "+pc0=02000000",
                    f"+img1={b}/jsmolka_arm.hex", "+pc1=0", "+run=3", "+mode1=jsmolka",
                    "+rwait=30"], "cached rockwrestler on ARM9, jsmolka arm on ARM7 with waits"),
        # the same with 30% of fetch and data accesses answered "not ready"
        ("exc_dual_wait", [f"+img0={b}/exc.hex", f"+img1={b}/exc.hex", "+pc0=0", "+pc1=0",
                           "+run=3", "+rwait=30"], "exc_dual, 30% random memory waits (replay)"),
        ("hazard_dual_wait", [f"+img0={b}/hazard0.hex", f"+img1={b}/hazard1.hex", "+pc0=02000000",
                              "+pc1=02000000", "+run=3", "+rwait=30"], "hazard_dual, 30% random waits"),
        ("dual_wait", [f"+img0={b}/rockwrestler.hex", "+pc0=02000000",
                       f"+img1={b}/jsmolka_arm.hex", "+pc1=0", "+run=3", "+mode1=jsmolka",
                       "+rwait=30"], "dual, 30% random waits"),
    ]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", required=True)
    ap.add_argument("--build", required=True)
    ap.add_argument("--assets", required=True)
    ap.add_argument("--only")
    ap.add_argument("--extra", default="")
    a = ap.parse_args()
    only = set(a.only.split(",")) if a.only else None
    failed = []
    for name, args, desc in tests(a.build, a.assets):
        if only and name not in only:
            continue
        cmd = shlex.split(a.sim) + args + shlex.split(a.extra)
        t0 = time.time()
        p = subprocess.run(cmd, capture_output=True, text=True)
        log = os.path.join(a.build, f"{name}.log")
        open(log, "w").write(p.stdout + p.stderr)
        ok = "TEST PASSED" in p.stdout
        cycles = next((l.split("=")[1] for l in p.stdout.splitlines() if l.startswith("cycles=")), "?")
        print(f"{'PASS' if ok else 'FAIL'}  {name:14s} {desc}  (cycles={cycles}, {time.time()-t0:.1f}s)")
        if not ok:
            failed.append(name)
            for line in p.stdout.splitlines()[-15:]:
                print("      " + line)
    if failed:
        print(f"{len(failed)} failed: {' '.join(failed)}")
        sys.exit(1)
    print("all ARM tests passed")


if __name__ == "__main__":
    main()
