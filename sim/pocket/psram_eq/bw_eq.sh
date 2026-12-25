#!/usr/bin/env bash
# nds_psram against REF's nds_psram, clock by clock at the port and the chip pins, under tb_bw's traffic (word writes
# with byte enables, 32- and 16-byte block writes, reads, block reads) at the card's parameters (B8 BW BW_EARLY STREAM
# CWF) with SBW (env SBW, default 1); each side on its own cram_model chips (the Pocket's, W_ADJ 1).
#   bw_eq.sh [REF=HEAD] [seeds] [reqs] [MUTANT_DEFINE]
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
ref=${1:-HEAD}; seeds=${2:-6}; reqs=${3:-3000}; mut=${4:-}
out=build/bw_eq${mut:+_$mut}; rm -rf "$out"; mkdir -p "$out"
git show "$ref:rtl/pocket/nds_psram.sv" | sed -E 's/\bmodule nds_psram\b/module old_nds_psram/; s/\bnds_pq_psram2\b/old_nds_pq_psram2/g;
    s/\bmodule nds_pq_cap\b/module old_nds_pq_cap/; s/\bnds_pq_cap (chip[01])/old_nds_pq_cap \1/g' > "$out/old.sv"
nice -n 10 tools/verilator-locked --binary --timing -O2 -j 3 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN \
    --top-module tb_bw -GSTREAM=1 -GCWF=1 -GBW_EARLY=1 -GSBW=${SBW:-1} -DBW_REF ${mut:+-D$mut} --Mdir "$out/obj" \
    rtl/mem/psx_pq_psram.sv rtl/pocket/nds_psram.sv "$out/old.sv" sim/phase1/cram_model.sv sim/phase1/sim_prims.sv \
    sim/pocket/psram_eq/tb_h1_eq.sv sim/pocket/psram_eq/tb_bw.sv > "$out/build.log" 2>&1 || { grep -E "%Error" "$out/build.log" | head >&2; exit 2; }
pass=0
for s in $(seq 1 "$seeds"); do
    nice -n 10 timeout 600 "$out/obj/Vtb_bw" +seed=$s +reqs=$reqs > "$out/seed$s.log" 2>&1 || true
    grep -q '^PASS' "$out/seed$s.log" && pass=$((pass + 1)) || true
done
grep -h "lockstep\|DIFF" "$out"/seed*.log | head -4
echo "bw_eq SBW ${SBW:-1} against $(git rev-parse --short "$ref")${mut:+ ($mut)}: $pass/$seeds PASS"
[ "$pass" = "$seeds" ]
