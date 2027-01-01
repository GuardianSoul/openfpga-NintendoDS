#!/usr/bin/env bash
# sim/ds/store_vfin_eq.sh [FRAMES [SEEDS]]: nds_g3d_store with the vertex records in gpu3d_gxfin's layout (VTX_FIN 1) against today's: the same
# records, pushed at the same clocks, must give the same beats and PSRAM accesses clock by clock (tb_g3d_store_bw, the card's parameters, the raster
# stalling at random, random traffic beside it). Then the planted bug: a fragment taken from the wrong word's beat. RG=1: the new one with VTX_RG. STREAM=FILE: a full-core run's records
set -euo pipefail
cd "$(dirname "$0")/../.."
frames=${1:-3}; seeds=${2:-4}
V=$PWD/tools/verilator-locked; B=build/store_vfin; rm -rf $B; mkdir -p $B
SRC="rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_store.sv rtl/ds/nds_mr_arb.sv rtl/pocket/nds_psram.sv rtl/mem/psx_pq_psram.sv
     sim/phase1/cram_model.sv sim/phase1/sim_prims.sv sim/pocket/psram_eq/tb_h1_eq.sv sim/ds/tb_g3d_store_bw.sv"
bld() { nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN \
        --top-module tb_g3d_store_bw -GWBLK=1 -GLBLK=1 -GBW_EARLY=1 -GVTX_FIN=$2 ${RG:+-GVTX_RG=$2} $3 --Mdir $B/$1 $SRC > $B/$1.log 2>&1 || { grep %Error $B/$1.log | head; exit 1; }; }
bld o 0 ""; bld n 1 ""; bld m 1 "-DSTORE_VFIN_MUT"
st=${STREAM:+"+stream=$STREAM"}
rc=0
for s in $(seq 1 $seeds); do
  for x in o n m; do [ $x = m ] && [ $s != 1 ] && continue
    nice -n 10 timeout 3600 $B/$x/Vtb_g3d_store_bw +seed=$s +frames=$frames +fill5 +vw4 $st +beatlog=$B/$x-$s.log +beatclk > $B/$x-$s.out 2>&1 || true; done
  r=$(grep -E '^(PASS|FAIL|STALL)|%Error' $B/n-$s.out | head -1 | cut -c1-160)
  if cmp -s $B/o-$s.log $B/n-$s.log; then echo "seed $s: same, $(wc -l < $B/o-$s.log) beats and accesses; $r"; else echo "seed $s: DIFFERENT; $r"; rc=1; fi
  case "$r" in PASS*) ;; *) rc=1;; esac
done
if grep -qE '^FAIL|%Error' $B/m-1.out; then echo "planted bug caught: $(grep -m1 -E '^FAIL|%Error' $B/m-1.out | cut -c1-140)"; else echo "planted bug NOT caught"; rc=1; fi
rm -f $B/*.log
exit $rc
