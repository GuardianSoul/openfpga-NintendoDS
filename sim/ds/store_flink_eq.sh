#!/bin/bash
# nds_g3d_store FLINK (the free slots and chunks as chains in the link RAMs) against the two FIFOs:
#   stream bench (pool of 32 slots, 128 chunks): every scene against its reference model, and the same beats and PSRAM accesses in the
#     same order (not scene 2: which polygons a full pool drops moves with its size, 31 for 32 slots); STREAM + DROP as on the card
#   bw bench (512 / 1,024, the card's block reads and writes, the real arbiter and PSRAM chips, the fabric beside it): the same beats
#   planted bugs: each must fail or differ
#   store_flink_eq.sh [seeds]
set -e
cd "$(dirname "$0")/../.."; B=${OUT:-build/store-flink}; mkdir -p $B; S=${1:-6}
V=${VERILATOR:-$PWD/tools/verilator-locked}; F="--binary --timing --assert -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN"
st() { nice -n 10 $V $F --top-module tb_g3d_store_stream -GSTREAM=1 -GDROP=1 -GWQ_AW=6 -GURG=1 -GFLINK=$2 ${3:+-D$3} --Mdir $B/$1 rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_store.sv \
    sim/ds/tb_g3d_store_stream.sv > $B/$1.log 2>&1 || { grep %Error $B/$1.log | head; exit 1; }; }
bw() { nice -n 10 $V $F --top-module tb_g3d_store_bw -GWBLK=1 -GLBLK=1 -GBW_EARLY=1 -GSBW=1 -GFLINK=$2 --Mdir $B/$1 rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_store.sv \
    rtl/ds/nds_mr_arb.sv rtl/pocket/nds_psram.sv rtl/mem/psx_pq_psram.sv sim/phase1/cram_model.sv sim/phase1/sim_prims.sv sim/pocket/psram_eq/tb_h1_eq.sv sim/ds/tb_g3d_store_bw.sv \
    > $B/$1.log 2>&1 || { grep %Error $B/$1.log | head; exit 1; }; }
run() { local o=$B/$1-$2-$3; nice -n 10 timeout 600 $B/$1/Vtb_g3d_store_stream +scene=$2 +seed=$3 +pslow=${4:-20} +beatlog=$o.b > $o.out 2>&1 || true
    cut -d' ' -f2- $o.b | grep '^beat' | md5sum | cut -c1-12 > $o.h; grep -v ' beat ' $o.b | grep ' R ' | cut -d' ' -f2- | md5sum | cut -c1-12 >> $o.h
    echo "$(tail -1 $o.b | cut -d' ' -f1)" > $o.c; rm -f $o.b; grep -m1 -E '%Error|ERROR' $o.out || grep -m1 -E '^(PASS|FAIL|STALL)' $o.out || echo "no result"; }
bad=0; same=0
if [ -z "$MUTONLY" ]; then rm -f $B/clk.txt
st s0 0; st s1 1; bw b0 0; bw b1 1
for sc in 0 1 2 4 5 6 7; do for s in $(seq 1 $S); do for d in 3 60; do
    a=$(run s0 $sc $s $d); b=$(run s1 $sc $s $d)
    case "$b" in PASS*) ;; *) echo "scene $sc seed $s pslow $d: $b"; bad=1;; esac; case "$a" in PASS*) ;; *) echo "(FIFO) scene $sc seed $s: $a"; bad=1;; esac
    if [ $sc = 2 ]; then echo "scene 2 seed $s pslow $d: $(grep -h '^DROP' $B/s0-2-$s.out $B/s1-2-$s.out | tr '\n' ' ')"
    elif [ $sc = 4 ] && [ "$(head -1 $B/s0-4-$s.h)" = "$(head -1 $B/s1-4-$s.h)" ]; then same=$((same+1))   # (the beats: how far the loader had read ahead when the restart comes moves with its clocks)
    elif cmp -s $B/s0-$sc-$s.h $B/s1-$sc-$s.h; then same=$((same+1)); else echo "scene $sc seed $s pslow $d: DIFFERENT"; bad=1; fi
    echo "$sc $(cat $B/s0-$sc-$s.c) $(cat $B/s1-$sc-$s.c)" >> $B/clk.txt
done; done; done
echo "stream bench: $same runs the same"; awk '{a[$1]+=$2; b[$1]+=$3} END {for (k in a) printf "  scene %s: clocks FIFO %d, FLINK %d (%+.3f %%)\n", k, a[k], b[k], 100 * (b[k] / a[k] - 1)}' $B/clk.txt | sort
for s in $(seq 1 $S); do for v in 0 1; do nice -n 10 timeout 900 $B/b$v/Vtb_g3d_store_bw +seed=$s +frames=4 +beatlog=$B/b$v.b > $B/b$v-$s.out 2>&1 || true; done
    r=$(grep -m1 -E '%Error|ERROR' $B/b1-$s.out || grep -m1 -E '^(PASS|FAIL|STALL)' $B/b1-$s.out); cmp -s $B/b0.b $B/b1.b && c=same || { c=DIFFERENT; bad=1; }
    case "$r" in PASS*) ;; *) bad=1;; esac; echo "bw seed $s: $r | beats $c ($(wc -l < $B/b1.b))"; done; rm -f $B/b?.b
fi
[ -d $B/s0 ] || st s0 0
for m in FLREF FLTAIL FLROOM FLBOTH FLCNT; do st m$m 1 STORE_${m}_MUT; hit=
    for x in "0 1" "1 1" "1 2" "2 1" "4 1" "6 1"; do set -- $x; r=$(run m$m $1 $2 3); run s0 $1 $2 3 > /dev/null
        case "$r" in PASS*) [ $1 = 2 ] || [ $1 = 4 ] || cmp -s $B/s0-$1-$2.h $B/m$m-$1-$2.h || hit="scene $1 seed $2: other beats";; *) hit="scene $1 seed $2: $(echo "$r" | cut -c1-110)";; esac; [ -n "$hit" ] && break; done
    if [ -n "$hit" ]; then echo "planted $m: caught, $hit"; else echo "planted $m: MISSED"; bad=1; fi; done
[ $bad = 0 ] && echo "store_flink_eq: PASS" || { echo "store_flink_eq: FAIL"; exit 1; }
