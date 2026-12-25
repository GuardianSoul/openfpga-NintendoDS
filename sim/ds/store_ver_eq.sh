#!/usr/bin/env bash
# sim/ds/store_ver_eq.sh REF [VERILATOR_ARGS]: nds_g3d_store this tree vs REF on tb_g3d_store_bw (WBLK 1 LBLK 1 BW_EARLY 1, the card's), beats and PSRAM accesses
# clock by clock (+beatclk); EXTRA: verilator args for the new side (a mutant)
set -euo pipefail
cd "$(dirname "$0")/../.."
REF=$1; EXTRA=${2:-}; frames=${FRAMES:-4}; seeds=${SEEDS:-4}
V=$PWD/tools/verilator-locked; B=build/store_eq${EXTRA:+_m}; rm -rf $B; mkdir -p $B/old
git show $REF:rtl/ds/nds_g3d_store.sv > $B/old/nds_g3d_store.sv
COMMON="rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_mr_arb.sv rtl/pocket/nds_psram.sv rtl/mem/psx_pq_psram.sv sim/phase1/cram_model.sv sim/phase1/sim_prims.sv sim/pocket/psram_eq/tb_h1_eq.sv sim/ds/tb_g3d_store_bw.sv"
bld() { nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN \
        --top-module tb_g3d_store_bw -GWBLK=1 -GLBLK=1 -GBW_EARLY=1 $3 --Mdir $B/$1 $2 $COMMON > $B/$1.log 2>&1 || { grep %Error $B/$1.log | head; exit 1; }; }
bld o $B/old/nds_g3d_store.sv ""
bld n rtl/ds/nds_g3d_store.sv "$EXTRA"
rc=0
for s in $(seq 1 $seeds); do
  for x in o n; do nice -n 10 timeout 3600 $B/$x/Vtb_g3d_store_bw +seed=$s +frames=$frames +beatlog=$B/$x-$s.log +beatclk > $B/$x-$s.out 2>&1 || true; done
  r=$(grep -E '^(PASS|FAIL|STALL)|%Error' $B/n-$s.out | head -1)
  if cmp -s $B/o-$s.log $B/n-$s.log; then echo "seed $s: same, $(grep -c beat -v $B/o-$s.log) lines; new: $r"
  else echo "seed $s: DIFFERENT at line $(cmp $B/o-$s.log $B/n-$s.log | awk '{print $NF}'); new: $r"; rc=1; fi
  case "$r" in PASS*) ;; *) rc=1;; esac
done
exit $rc
