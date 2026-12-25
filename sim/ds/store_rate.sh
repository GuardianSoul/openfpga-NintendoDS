#!/usr/bin/env bash
# System cycles a polygon in a long list: the 3D store's writes and the list's DMA reads on the card's main-RAM path (tb_store_rate.sv), at
# nds_psram SBW_EARLY 0, 1 and 2. The Pocket (NDSPlay080, SBW_EARLY 0): 31.6, 34.9, 35.9, 36.5; the DS: 27.0, 28.0, 27.0 (4 lights 30.0), 36.0
set -euo pipefail
cd "$(dirname "$0")/../.."; o=build/store_rate; mkdir -p $o
for e in 0 1 2; do
    nice -n 10 tools/verilator-locked --binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-MULTIDRIVEN --top-module tb_store_rate -GSBW_EARLY=$e --Mdir $o/e$e rtl/gpu3d/gpu3d_ram.sv \
        rtl/ds/nds_g3d_store.sv rtl/ds/nds_mr_arb.sv rtl/pocket/nds_psram.sv rtl/mem/psx_pq_psram.sv sim/phase1/cram_model.sv sim/phase1/sim_prims.sv sim/pocket/psram_eq/tb_h1_eq.sv \
        sim/ds/tb_store_rate.sv > $o/e$e.log 2>&1 || { grep -m5 %Error $o/e$e.log; exit 1; }
    for a in "nv=3 +w100=375" "nv=3 +w100=675" "nv=3 +w100=750" "nv=4 +w100=500"; do nice -n 10 timeout 60 $o/e$e/Vtb_store_rate +$a | grep -E '^nv|ERROR'; done
done
