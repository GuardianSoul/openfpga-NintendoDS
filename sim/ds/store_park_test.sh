#!/bin/sh
# nds_g3d_store PARK: a raster restart while the loader waits for room (tb_g3d_store_stream scenes 10 and 11), at a small
# pool and at the card's, the restart of scene 4, and three mutants; without a restart every beat and PSRAM access as before
# (OLD, default 360c5efee, the store before PARK)
set -e
cd "$(dirname "$0")/../.."
V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
B=build/store-park; mkdir -p $B; fail=0; S=rtl/ds/nds_g3d_store.sv
SM="-GSTREAM=1 -GDROP=1"; CARD="$SM -GSL=9 -GCL=10 -GFLINK=1 -GWQ_AW=6 -GURG=1 ${ORDX:+-GORDX=$ORDX}"
build() { n=$1; s=$2; shift 2
    nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL "$@" --top-module tb_g3d_store_stream \
        --Mdir $B/$n rtl/gpu3d/gpu3d_ram.sv $s sim/ds/tb_g3d_store_stream.sv > $B/$n.log 2>&1 || { grep %Error $B/$n.log | head; exit 1; }; }
run() { timeout 300 $B/$1/Vtb_g3d_store_stream +scene=$2 +seed=$3 +sgap=4 $4 2>&1 | grep -E '^(PASS|FAIL|STALL)|%Error:' | head -1; }
A="lst != L_IDLE \&\& lst != L_HDAT \&\& lst != L_VDAT;"
sed "s/parameter bit PARK = 1'b1/parameter bit PARK = 1'b0/" $S > $B/m0.sv
sed "s/f_clr \&\& $A/f_clr \&\& lst == L_ROOM;/" $S > $B/mr.sv
sed "s/f_clr \&\& $A/f_clr \&\& lst != L_IDLE;/" $S > $B/mf.sv
for m in m0 mr mf; do cmp -s $S $B/$m.sv && { echo "$m not applied"; exit 1; }; done
git show ${OLD:-360c5efee}:$S > $B/old.sv
build sm $S $SM & p1=$!; build card $S $CARD & p2=$!; wait $p1; wait $p2
build old $B/old.sv $CARD & p1=$!; build m0 $B/m0.sv $CARD & p2=$!; wait $p1; wait $p2
build mr $B/mr.sv $SM & p1=$!; build mf $B/mf.sv $CARD & p2=$!; wait $p1; wait $p2
for b in sm card; do for s in 1 2 3 4 5 6 7 8; do for sc in 4 10 11; do r=$(run $b $sc $s)
    case "$r" in PASS*) ;; *) fail=1; echo "$b scene $sc seed $s: $r";; esac; done; done; done
echo "restarts (scenes 4, 10, 11, 8 seeds, 2 pools): $([ $fail = 0 ] && echo PASS || echo FAIL)"
for x in "old 10" "m0 10" "mr 10" "mf 11"; do set -- $x; c=0; for s in 1 2 3 4 5 6 7 8; do case "$(run $1 $2 $s)" in PASS*) ;; *) c=$((c+1));; esac; done
    echo "$1 scene $2: $c of 8 fail (expected: some)"; [ $c != 0 ] || fail=1; done
for sc in 0 1 5 6 7 8 9; do for s in 1 2; do run card $sc $s +beatlog=$B/a.log > /dev/null; run old $sc $s +beatlog=$B/b.log > /dev/null
    [ -s $B/a.log ] && cmp -s $B/a.log $B/b.log || { echo "scene $sc seed $s: differs from the old store"; fail=1; }; done; done
[ $fail = 0 ] && echo "store_park_test: PASS" || { echo "store_park_test: FAIL"; exit 1; }
