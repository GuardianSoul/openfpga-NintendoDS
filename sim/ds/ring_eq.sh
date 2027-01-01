#!/bin/bash
# ring_eq.sh BUILD_DIR BASE_REF: nds_g3d_ring against BASE_REF's, clock for clock on tb_g3d_ring (every output, addresses while asked for), at the card's
# settings, with the late lines' copy, with NX2 and with RING3, frames cut short included. Planted bugs (G3D_STT_MUT, G3D_WY_MUT) must differ
# or stop at the ring's own check. (RING3, off on the card, has a fault of its own with cut frames, the base's too: only the clocks are compared)
cd "$(dirname "$0")/../.." || exit 2
B=$1; mkdir -p $B; V=${VERILATOR:-tools/verilator-locked}; fail=0
if [ -f "$2" ]; then cp "$2" $B/base.v; else git show $2:rtl/ds/nds_g3d_ring.sv > $B/base.v || exit 2; fi
sed 's/\bmodule nds_g3d_ring\b/module nds_g3d_ring_b/' $B/base.v > $B/nds_g3d_ring_b.sv; grep -q "module nds_g3d_ring_b" $B/nds_g3d_ring_b.sv || exit 2
b() { t=$1; shift; nice -n 10 $V --binary --timing -j 8 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN -Wno-BLKANDNBLK --top-module tb_g3d_ring +define+RING_BASE \
      -GYLAG=2 -GRPRI=1 -GWYLD=1 -GFENCE=1 -GCS=1 -GLEAD=192 -GRH_AT=2800 -GRA=1 -GFGI=1 "$@" --Mdir $B/$t rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_ring.sv $B/nds_g3d_ring_b.sv sim/ds/tb_g3d_ring.sv > $B/$t.log 2>&1 || { grep %Error $B/$t.log | head; exit 2; }; }
b card; b llr -GLLR=1; b nx2 -GNX2=1; b r3 -GRING3=1 -GRA=0; b stt +define+G3D_STT_MUT; b wy +define+G3D_WY_MUT
for d in card llr nx2 r3 stt wy; do
  for a in "" "+busy=1 +wlag=60" "+busy=1 +wlag=60 +heavy=4 +slow=150" "+busy=1 +wlag=60 +slow=40 +cut=20" "+busy=1 +wlag=60 +slow=40 +cut=20 +cuta=1"; do for s in 1 2 3 4; do echo "$s $a"; done; done |
    xargs -P 4 -I{} sh -c 'set -- {}; s=$1; shift; nice -n 10 '$B/$d'/Vtb_g3d_ring +wack0=1 +seed=$s +frames=12 "$@" 2>&1' > $B/$d.out
  n=$(grep -c "^EQ" $B/$d.out); c=$(awk '/^EQ/{a+=$2; b+=$4} END{print a+0, b+0}' $B/$d.out); e=$(grep -c "nds_g3d_ring:" $B/$d.out); echo "$d: $n runs, clocks that differ / all: $c, the ring's own checks: $e"
  case $d in stt|wy) [ "${c%% *}" != 0 ] || [ $e != 0 ] || { echo "  $d MISSED"; fail=1; } ;; *) [ "$n" = 20 ] && [ "${c%% *}" = 0 ] && [ $e = 0 ] || { echo "  $d WRONG"; fail=1; } ;; esac
done
[ $fail = 0 ] && echo "ring_eq: the same, both bugs caught" || echo "ring_eq: FAIL"; exit $fail
