#!/usr/bin/env bash
# nds_psram BWM (the write buffer in an M10K): store_sbe_test's bench at the card's settings with BWM 0 and 1: the same beats for the raster, every
# fabric word right and the same times; nds_psram compares the block's word with the MLAB's on every clk_mem. Then two planted bugs, which must fail.
#   psram_bwm_test.sh [frames] [seeds] [fabric percent]
set -euo pipefail
cd "$(dirname "$0")/../.."
o=build/psram_bwm; mkdir -p $o; frames=${1:-4}; seeds=${2:-3}; pct=${3:-40}; rc=0
build() {   # build NAME BWM [define]
    nice -n 10 tools/verilator-locked --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN --top-module tb_g3d_store_bw \
        -GWBLK=1 -GLBLK=1 -GBW_EARLY=1 -GSBW=1 -GSBW_LC=4 -GSBW_EARLY=1 -GFG=1 -GB16=1 -GVTX_FIN=1 -GFLINK=1 -GORDX=1 -GBWM=$2 ${3:+-D$3} --Mdir $o/$1 rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_store.sv \
        rtl/ds/nds_mr_arb.sv rtl/pocket/nds_psram.sv rtl/mem/psx_pq_psram.sv sim/phase1/cram_model.sv sim/phase1/sim_prims.sv sim/pocket/psram_eq/tb_h1_eq.sv sim/ds/tb_g3d_store_bw.sv \
        > $o/$1.log 2>&1 || { grep -m5 %Error $o/$1.log; exit 1; }
}
run() {     # run NAME SEED: 1 if the bench or nds_psram found an error
    nice -n 10 timeout 600 $o/$1/Vtb_g3d_store_bw +seed=$2 +frames=$frames +fabric=$pct +fabmix +vw4 +fill5 +sgap=4 +beatlog=$o/$1.beats > $o/$1.out 2>&1 || true
    ! grep -q ERROR $o/$1.out && grep -qE '^PASS' $o/$1.out
}
build b0 0; build b1 1
for s in $(seq 1 $seeds); do
    run b0 $s || { echo "seed $s: BWM 0 fails: $(grep -m1 -E 'ERROR|^FAIL|^STALL' $o/b0.out)"; rc=1; }
    run b1 $s || { echo "seed $s: BWM 1 fails: $(grep -m1 -E 'ERROR|^FAIL|^STALL' $o/b1.out)"; rc=1; }
    cmp -s $o/b0.beats $o/b1.beats && cmp -s <(grep -v "^- " $o/b0.out) <(grep -v "^- " $o/b1.out) && echo "seed $s: beats, words and times the same: $(grep -E '^PASS' $o/b1.out | head -1 | cut -c1-200)" || { echo "seed $s: DIFFERENT"; rc=1; }
done
for m in PSRAM_BWM_WA_MUT PSRAM_BWM_KN_MUT; do
    build mut 1 $m; bad=0; for s in $(seq 1 $seeds); do run mut $s || bad=1; done
    [ $bad = 1 ] && echo "planted $m: caught ($(grep -c 'ERROR: BWM' $o/mut.out) differing words; $(grep -v 'ERROR: BWM' $o/mut.out | grep -m1 -E 'ERROR|^FAIL|^STALL' | cut -c1-140))" || { echo "planted $m: NOT CAUGHT"; rc=1; }
done
rm -f $o/*.beats; [ $rc = 0 ] && echo "psram_bwm_test: PASS" || echo "psram_bwm_test: FAIL"; exit $rc
