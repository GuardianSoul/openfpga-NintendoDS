#!/usr/bin/env bash
# The PSRAM sync-burst probe in simulation (tb_psb.sv, check.py; docs/results/psram-sbprobe-20261201).
#   run.sh [scenario ...]     scenarios: normal stuck flip resume warm stop wadj (default: all); BW_EARLY=0 in the
#                             environment builds the probe card's controller (GPU3D 0: block writes go with their last word)
#   run.sh mutants            the planted faults, each must make its scenario fail
# env: PSB_WORK (default build/psb), SEED
set -euo pipefail
cd "$(dirname "$0")/../../.."
out=${PSB_WORK:-build/psb${BW_EARLY:+_bwe$BW_EARLY}}; mkdir -p "$out"
W_MAIN=4096
SRC="rtl/pocket/nds_psram.sv rtl/pocket/nds_psb.sv sim/phase1/cram_model.sv sim/phase1/sim_prims.sv sim/pocket/psb/tb_psb.sv"
build() {   # build NAME [verilator args]: one Verilator build at a time (tools/verilator-locked), -j 4, nice 10
    local name=$1; shift
    [ -x "$out/$name/Vtb_psb" ] && return 0
    nice -n 10 tools/verilator-locked --binary --timing -O2 -j 4 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL \
        -Wno-MULTIDRIVEN --top-module tb_psb -GW_MAIN=$W_MAIN -GBW_EARLY=${BW_EARLY:-1} "$@" --Mdir "$out/$name" $SRC > "$out/$name.build.log" 2>&1 \
        || { grep -E "%Error" "$out/$name.build.log" | head >&2; return 2; }
}
# an old log for resume/warm: launch 3's header (3 launches, 7 records), its last step 5 of pass 1, the last progress at
# 90 s or 100 s of 100 s, and 7 records of launch 3
oldlog() {   # oldlog FILE LAST_PROGRESS
    python3 - "$1" "$2" <<'PY'
import sys
f, lp = sys.argv[1], int(sys.argv[2])
h = [0x31425350, (2 << 24) | (6 << 16) | (7 << 8) | 10,   # (version 2: LC 6, WL 7)
     3, (1 << 28) | (5 << 24) | (1 << 16) | 3, 100, lp, 0, 0, 7, 0, 1, 0, 0, 0, 0]   # (XOR check)
x = 0
for v in h:
    x ^= v
h.append(x)
w = h + [0] * 48
for i in range(7):
    w += [(0xA5 << 24) | ((i % 11 + 1) << 20) | (1 << 8) | 3] + [0] * 15
open(f, 'w').write('\n'.join('%08x' % x for x in w) + '\n')
PY
}
run() {   # run SCENARIO BUILD [plusargs]: the tb, then check.py
    local scen=$1 b=$2; shift 2
    local d="$out/$b.$scen"
    nice -n 10 timeout 1800 "$out/$b/Vtb_psb" +seed=${SEED:-1} +dump="$d.hex" "$@" > "$d.log" 2>&1 || true
    python3 sim/pocket/psb/check.py "$scen" "$d.hex" "$d.log" $W_MAIN 2 7 > "$d.check" 2>&1 && { head -1 "$d.check"; return 0; } \
        || { cat "$d.check"; return 1; }
}
scenario() {   # scenario NAME BUILD
    case $1 in
        normal) run normal "$2" +passes=2 ;;
        stuck)  run stuck "$2" +passes=1 +c1_stuck=1000 ;;
        flip)   run flip "$2" +passes=1 +c0_flip=500 +c0_flipbit=5 ;;
        resume) oldlog "$out/old_hung.hex" 90; run resume "$2" +passes=2 +preload="$out/old_hung.hex" ;;
        warm)   oldlog "$out/old_ok.hex" 100; run warm "$2" +passes=1 +preload="$out/old_ok.hex" ;;
        stop)   run stop "$2" +passes=9 +stop_at=150000 +ds_ops=2000 ;;
        wadj)   run wadj "$2" +passes=1 ;;
    esac
}
rc=0
if [ "${1:-}" = mutants ]; then
    # each planted fault must fail the scenario that covers it
    for m in "PQ_TO_MUT stuck" "PSRAM_RDTO_MUT stuck" "PSRAM_SWQ_MUT normal" "PSB_LANE_MUT flip" "PSB_WD_MUT,PSRAM_RDTO_MUT stuck"; do
        def=${m% *} scen=${m#* }; name=mut_${def//,/_}
        args=(); IFS=, read -ra ds <<< "$def"; for x in "${ds[@]}"; do args+=(-D$x); done
        build "$name" -GW_ADJ=1 "${args[@]}" || { echo "mutant $def: build failed"; rc=1; continue; }
        if scenario "$scen" "$name" > "$out/$name.verdict" 2>&1; then echo "mutant $def ($scen): MISSED"; rc=1
        else echo "mutant $def ($scen): caught: $(grep -m1 -E '^ +|FAIL' "$out/$name.verdict" | head -c 200)"; fi
        rm -rf "$out/$name"
    done
    exit $rc
fi
# the chips as the test Pocket measured them (2026-12-02): burst-write latency LC + 1 (W_ADJ 1), which the probe's
# WL = LC + WOFS (1) matches; wadj: chips at LC (W_ADJ 0), the probe one clock late
build base -GW_ADJ=1
grep -q wadj <<< "${*:-normal stuck flip resume warm stop wadj}" && build wadj -GW_ADJ=0
for s in ${*:-normal stuck flip resume warm stop wadj}; do
    if [ "$s" = wadj ]; then scenario wadj wadj || rc=1; else scenario "$s" base || rc=1; fi
done
exit $rc
