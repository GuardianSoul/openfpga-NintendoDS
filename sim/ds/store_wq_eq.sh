#!/bin/sh
# plan-next §24 A+B: nds_g3d_store with a 64-record write queue (WQ_AW 6) and URG against the 16-record base (WQ_AW 4):
# the same PSRAM writes (address and word, in order) and the same beats (each run also checked against the
# testbench's reference model: PASS), on fast and slow PSRAM; and a mutant (the queue's full test 2 entries late)
# that must differ or fail.
set -e
cd "$(dirname "$0")/../.."
V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
B=build/store-wq
mkdir -p $B
build() {  # build NAME WQ_AW URG [store source]
    nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL \
        --top-module tb_g3d_store_stream -GSTREAM=1 -GDROP=1 -GWQ_AW=$2 -GURG=$3 --Mdir $B/$1 \
        rtl/gpu3d/gpu3d_ram.sv ${4:-rtl/ds/nds_g3d_store.sv} sim/ds/tb_g3d_store_stream.sv > $B/$1.log 2>&1 \
        || { grep %Error $B/$1.log | head; exit 1; }
}
run() {  # run NAME SCENE SEED PSLOW -> result line; writes $B/NAME-SCENE-SEED-PSLOW.{w,b}
    o=$B/$1-$2-$3-$4
    timeout 900 $B/$1/Vtb_g3d_store_stream +scene=$2 +seed=$3 +pslow=$4 +beatlog=$o.log > $o.out 2>&1 || true
    grep ' psram W ' $o.log | cut -d' ' -f4- > $o.w
    grep ' beat ' $o.log | cut -d' ' -f3- > $o.b
    echo "$(grep -E '^(PASS|FAIL|STALL)|%Error' $o.out | head -1) | $(grep STATS $o.out) | writes $(wc -l < $o.w)"
}
build base 4 0; build new 6 1
sed 's/assign po_ready = wq_n < QN'"'"'((1 << QA) - 2)/assign po_ready = wq_n < QN'"'"'(1 << QA)/' rtl/ds/nds_g3d_store.sv > $B/mutant.sv
cmp -s rtl/ds/nds_g3d_store.sv $B/mutant.sv && { echo "mutant not applied"; exit 1; }
build mut 6 1 $B/mutant.sv
fail=0; mcaught=0
for c in "0 1 3" "0 2 40" "0 3 120" "1 1 40" "5 1 3" "5 2 60" "6 1 30" "7 1 120"; do
    set -- $c
    rb=$(run base $1 $2 $3); rn=$(run new $1 $2 $3); rm=$(run mut $1 $2 $3)
    sw=same; cmp -s $B/base-$1-$2-$3.w $B/new-$1-$2-$3.w || sw=DIFFER
    sb=same; cmp -s $B/base-$1-$2-$3.b $B/new-$1-$2-$3.b || sb=DIFFER
    mw=same; cmp -s $B/base-$1-$2-$3.w $B/mut-$1-$2-$3.w || mw=DIFFER
    echo "scene $1 seed $2 pslow $3: base [$rb] new [$rn] writes $sw beats $sb; mutant [$rm] writes $mw"
    case "$rb$rn" in *FAIL*|*STALL*|*Error*) fail=1;; esac
    [ $sw = same ] && [ $sb = same ] || fail=1
    case "$rm" in PASS*) [ $mw = DIFFER ] && mcaught=1;; *) mcaught=1;; esac
done
[ $mcaught = 1 ] && echo "mutant caught" || { echo "mutant NOT caught"; fail=1; }
[ $fail = 0 ] && echo "STORE WQ EQ PASS" || { echo "STORE WQ EQ FAIL"; exit 1; }
