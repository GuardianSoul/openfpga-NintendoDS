#!/bin/sh
# ring_fence.sh BUILD_DIR : nds_g3d_ring FENCE at the card's settings, the shared write FIFO busy (+busy=1) and not; FENCE 0
# beside it, and the planted bug RING_FENCE_MUT (the line's words not waited for), which a stale read must catch
B=$1; V=${VERILATOR:-$(dirname "$0")/../../tools/verilator-locked}; mkdir -p $B; fail=0
b() { $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN -Wno-BLKANDNBLK --top-module tb_g3d_ring \
      -GYLAG=2 -GRPRI=1 -GWYLD=1 -GFENCE=$2 $3 --Mdir $B/$1 rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_ring.sv sim/ds/tb_g3d_ring.sv > $B/$1.log 2>&1 || { grep %Error $B/$1.log | head; exit 1; }; }
b f0 0; b f1 1; b mut 1 +define+RING_FENCE_MUT
for a in "+busy=0" "+busy=1 +wlag=60" "+busy=99 +wslow=20 +slow=20" "+busy=1 +wlag=60 +heavy=4 +slow=150"; do for d in f0 f1 mut; do for s in 1 2 3; do
  o=$($B/$d/Vtb_g3d_ring +seed=$s +frames=8 +wack0=1 $a 2>&1 | grep -E "^busy|^tb_g3d_ring|^PASS|^FAIL|ERROR" | tr '\n' ' '); echo "$d $a seed $s: $o"
  case "$d $a $o" in mut*wslow*PASS*) echo "  MUTANT MISSED"; fail=1 ;; mut*) ;; *PASS*) ;; *) fail=1 ;; esac
done; done; done
exit $fail
