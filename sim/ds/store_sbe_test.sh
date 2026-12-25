#!/usr/bin/env bash
# The 3D store, the raster's reads of the frame before and the fabric (single writes, block writes, 4-, 8- and 16-word reads) on one main-RAM
# port at the card's settings, with nds_psram SBW_EARLY 0, 1 and 2 (tb_g3d_store_bw.sv): the same beats for the raster, every fabric word right,
# and what each kind of access takes.   store_sbe_test.sh [frames] [seeds] [fabric percent]
set -euo pipefail
cd "$(dirname "$0")/../.."
o=build/store_sbe; mkdir -p $o; frames=${1:-4}; seeds=${2:-2}; pct=${3:-40}; rc=0
for e in 0 1 2; do
    nice -n 10 tools/verilator-locked --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN --top-module tb_g3d_store_bw \
        -GWBLK=1 -GLBLK=1 -GBW_EARLY=1 -GSBW=1 -GSBW_LC=4 -GSBW_EARLY=$e -GFG=1 -GB16=1 -GVTX_FIN=1 -GFLINK=1 -GORDX=1 --Mdir $o/e$e rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_store.sv \
        rtl/ds/nds_mr_arb.sv rtl/pocket/nds_psram.sv rtl/mem/psx_pq_psram.sv sim/phase1/cram_model.sv sim/phase1/sim_prims.sv sim/pocket/psram_eq/tb_h1_eq.sv sim/ds/tb_g3d_store_bw.sv \
        > $o/e$e.log 2>&1 || { grep -m5 %Error $o/e$e.log; exit 1; }
done
for s in $(seq 1 $seeds); do for e in 0 1 2; do
    nice -n 10 timeout 600 $o/e$e/Vtb_g3d_store_bw +seed=$s +frames=$frames +fabric=$pct +fabmix +vw4 +fill5 +sgap=4 +beatlog=$o/b$e.txt > $o/e$e-$s.out 2>&1 || true
    r=$(grep -E '^(PASS|FAIL|STALL)' $o/e$e-$s.out | head -1); grep -q ERROR $o/e$e-$s.out && r="FAIL (ERROR)"; [ "${r#PASS}" != "$r" ] || rc=1
    cmp -s $o/b0.txt $o/b$e.txt && m=same || { m=DIFFERENT; rc=1; }
    echo "== SBW_EARLY $e seed $s: beats against 0 $m; $(echo "$r" | cut -c1-260)"; grep -E '^(fabric|raster)' $o/e$e-$s.out
done; done
rm -f $o/b?.txt; [ $rc = 0 ] && echo "store_sbe_test: PASS" || echo "store_sbe_test: FAIL"; exit $rc
