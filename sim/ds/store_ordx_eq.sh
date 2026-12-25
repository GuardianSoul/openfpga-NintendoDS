#!/bin/bash
# nds_g3d_store ORDX (the polygon order's bit 10 in the link RAM's free width) against the two tables, with and without FLINK:
#   stream bench (pool of 32 slots, 128 chunks, STREAM + DROP as on the card): scenes 0 to 7 against their reference model, and every beat and
#     PSRAM access on the same clock; scene 8 (a late frame the next sort abandons): the line being drawn comes out whole, with the same
#     beats, and the next frame right; scene 9 (the loader still in that line): the next frame right
#   bw bench (512 / 1,024, the card's block reads and writes, the real arbiter and PSRAM chips, the fabric beside it): the same clocks
#   ORDX 0 against the store of REF (default: the commit before the change)
#   planted bugs: each must fail
# Inside the store the two tables as they were stand beside it: every order entry and link used is compared with theirs
#   store_ordx_eq.sh [seeds]
cd "$(dirname "$0")/../.."; B=${OUT:-build/store-ordx}; mkdir -p $B; S=${1:-6}; REF=${REF:-58f0828b1}; J=${J:-2}
V=${VERILATOR:-$PWD/tools/verilator-locked}; F="--binary --timing --assert -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN"
git show $REF:rtl/ds/nds_g3d_store.sv > $B/old_store.sv; sed 's/, \.ORDX(ORDX)//' sim/ds/tb_g3d_store_stream.sv > $B/old_tb.sv
# st NAME FLINK ORDX [define | old]
st() { local src=rtl/ds/nds_g3d_store.sv tb=sim/ds/tb_g3d_store_stream.sv def=; case "${4:-}" in old) src=$B/old_store.sv; tb=$B/old_tb.sv;; ?*) def=-D$4;; esac
    nice -n 10 $V $F --top-module tb_g3d_store_stream -GSTREAM=1 -GDROP=1 -GWQ_AW=6 -GURG=1 -GFLINK=$2 -GORDX=$3 $def --Mdir $B/$1 rtl/gpu3d/gpu3d_ram.sv $src $tb \
    > $B/$1.log 2>&1 || { grep %Error $B/$1.log | head; exit 1; }; }
bw() { nice -n 10 $V $F --top-module tb_g3d_store_bw -GWBLK=1 -GLBLK=1 -GBW_EARLY=1 -GSBW=1 -GFLINK=$2 -GORDX=$3 --Mdir $B/$1 rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_store.sv \
    rtl/ds/nds_mr_arb.sv rtl/pocket/nds_psram.sv rtl/mem/psx_pq_psram.sv sim/phase1/cram_model.sv sim/phase1/sim_prims.sv sim/pocket/psram_eq/tb_h1_eq.sv sim/ds/tb_g3d_store_bw.sv \
    > $B/$1.log 2>&1 || { grep %Error $B/$1.log | head; exit 1; }; }
# run NAME SCENE SEED PSLOW: hash of the whole log (clocks), of the beats without them, the verdict
run() { local o=$B/$1-$2-$3-$4; nice -n 10 timeout 900 $B/$1/Vtb_g3d_store_stream +scene=$2 +seed=$3 +pslow=$4 +sgap=4 +beatlog=$o.b +ordxmon > $o.out 2>&1
    echo "$(md5sum < $o.b | cut -c1-12) $(cut -d' ' -f2- $o.b | grep '^beat' | md5sum | cut -c1-12) $(wc -l < $o.b)" > $o.h; rm -f $o.b
    grep -m1 -E '%Error|ERROR' $o.out || grep -m1 -E '^(PASS|FAIL|STALL)' $o.out || echo "no result"; }
one() { local fl=$1 sc=$2 s=$3 d=$4 a b h0 h1 r=; a=$(run s${fl}0 $sc $s $d); b=$(run s${fl}1 $sc $s $d); h0=$B/s${fl}0-$sc-$s-$d; h1=$B/s${fl}1-$sc-$s-$d
    case "$a" in PASS*) ;; *) r="(ORDX 0) $a";; esac; case "$b" in PASS*) ;; *) r="$r $b";; esac
    if [ $sc = 8 ]; then [ "$(cut -d' ' -f2 $h0.h)" = "$(cut -d' ' -f2 $h1.h)" ] || r="$r other beats"
    elif [ $sc != 9 ]; then cmp -s $h0.h $h1.h || r="$r DIFFERENT"; fi
    if [ $sc -lt 8 ]; then run o${fl} $sc $s $d > /dev/null; cmp -s $h0.h $B/o$fl-$sc-$s-$d.h || r="$r (ORDX 0 differs from $REF)"; fi
    echo "FLINK $fl scene $sc seed $s pslow $d: ${r:-same} | $(cut -d' ' -f3 $h1.h) events | $(grep -h -o 'ORDX: .*' $h1.out | tail -1)"; }
export -f run one; export B REF
if [ -z "$MUTONLY" ]; then
for fl in 0 1; do st s${fl}0 $fl 0; st s${fl}1 $fl 1; st o$fl $fl 0 old; bw b${fl}0 $fl 0; bw b${fl}1 $fl 1; done
for fl in 0 1; do for sc in 0 1 2 4 5 6 7 8 9; do for s in $(seq 1 $S); do for d in 3 60; do echo $fl $sc $s $d; done; done; done; done | xargs -P $J -L 1 bash -c 'one "$@"' _ | sort > $B/runs.txt
grep -v ": same" $B/runs.txt; awk '{k = $1 " " $2 " " $3 " " $4; n[k]++; if ($0 ~ /: same/) g[k]++; for (i = 1; i < NF; i++) { if ($(i+1) == "order") c[k] += $i; if ($i == "waited") w[k] += $(i+1) } } END {for (k in n) print k ": " g[k]+0 " of " n[k] " runs the same; " c[k]+0 " order entries compared, loader waits " w[k]+0 " clocks"}' $B/runs.txt | sort
for fl in 0 1; do for s in $(seq 1 $S); do
    for v in 0 1; do nice -n 10 timeout 1800 $B/b$fl$v/Vtb_g3d_store_bw +seed=$s +frames=4 +sgap=4 +beatclk +beatlog=$B/b$fl$v.b > $B/b$fl$v-$s.out 2>&1 & done; wait
    r=$(grep -m1 -E '%Error|ERROR' $B/b${fl}1-$s.out || grep -m1 -E '^(PASS|FAIL|STALL)' $B/b${fl}1-$s.out); cmp -s $B/b${fl}0.b $B/b${fl}1.b && c="the same clocks" || c=DIFFERENT
    echo "bw FLINK $fl seed $s: $(echo "$r" | cut -c1-60) | $c ($(wc -l < $B/b${fl}1.b) events)"; done; rm -f $B/b$fl?.b; done
fi
for m in STORE_OX_ORD_MUT STORE_OX_LINK_MUT STORE_OX_WAIT_MUT; do st m$m 0 1 $m; hit=
    for x in "5 1" "6 1" "8 1" "8 2" "8 3" "8 4" "9 1" "9 2" "9 3" "9 4" "9 5" "9 6"; do set -- $x; r=$(run m$m $1 $2 3); case "$r" in PASS*) ;; *) hit="scene $1 seed $2: $(echo "$r" | cut -c1-150)"; break;; esac; done
    echo "planted $m: ${hit:-MISSED}"; done
