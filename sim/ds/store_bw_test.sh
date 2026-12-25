#!/usr/bin/env bash
# core_top_ds STORE_BW (plan-next §26 option a): nds_g3d_store on nds_mr_arb + nds_psram + two cram_model chips, with
# the fabric's traffic beside it (tb_g3d_store_bw.sv), the switch on (WBLK 1, LBLK 1, BW_EARLY 1) and off. Each run
# checks every beat against the frame's records and render order and every fabric read; the on and off beat logs
# must then be identical. Mutants of each new path must fail.
#   store_bw_test.sh [frames] [seeds]                 random frames
#   STREAM=FILE [SKIP=N] store_bw_test.sh [frames]    a full-core run's store input (nds_g3d_store +g3dstream)
#   store_bw_test.sh mutate [frames]                  the mutants (random frames, seed 1)
set -euo pipefail
cd "$(dirname "$0")/../.."
V=${VERILATOR:-$PWD/tools/verilator-locked}
B=${OUT:-build/store-bw}
mode=check; [ "${1:-}" = mutate ] && { mode=mutate; shift; }
frames=${1:-3}; seeds=${2:-3}
mkdir -p $B
SRC="rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_store.sv rtl/ds/nds_mr_arb.sv rtl/pocket/nds_psram.sv rtl/mem/psx_pq_psram.sv
     sim/phase1/cram_model.sv sim/phase1/sim_prims.sv sim/pocket/psram_eq/tb_h1_eq.sv sim/ds/tb_g3d_store_bw.sv"
build() {  # build NAME WBLK LBLK BW_EARLY [DEFINE]   (SBW=1 in the environment: block writes as synchronous bursts, the card's setting; its own OUT)
    [ -x $B/$1/Vtb_g3d_store_bw ] && [ -z "${REBUILD:-}" ] && return 0
    nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN \
        --top-module tb_g3d_store_bw -GWBLK=$2 -GLBLK=$3 -GBW_EARLY=$4 -GSBW=$([ $2 = 1 ] && echo ${SBW:-0} || echo 0) ${5:+-D$5} --Mdir $B/$1 $SRC > $B/$1.log 2>&1 \
        || { grep %Error $B/$1.log | head; exit 1; }
}
run() {  # run NAME SEED LOG -> the result line
    local a="+seed=$2 +frames=$frames +beatlog=$3"
    # (a stream's frames: each frame's beat count and hash, not every beat)
    [ -n "${STREAM:-}" ] && a="+seed=$2 +frames=$frames +hashlog=$3 +stream=$STREAM +skip=${SKIP:-0}"
    nice -n 10 timeout ${TMO:-3600} $B/$1/Vtb_g3d_store_bw $a > $3.out 2>&1 || true
    grep -E '^(PASS|FAIL|STALL)|%Error|ERROR' $3.out | head -1
}
fail=0
if [ $mode = check ]; then
    build off 0 0 0; build on 1 1 1; build onl 1 1 0
    [ -n "${STREAM:-}" ] && seeds=1
    for s in $(seq 1 $seeds); do
        for b in off on onl; do
            r=$(run $b $s $B/$b-$s.log); echo "$b seed $s: $r"; case "$r" in PASS*) ;; *) fail=1;; esac
        done
        for b in on onl; do
            if cmp -s $B/off-$s.log $B/$b-$s.log; then echo "beats $b = off, seed $s: same ($(wc -l < $B/off-$s.log) beats)"
            else echo "beats $b = off, seed $s: DIFFERENT"; fail=1; fi
        done
        grep -h '^frame ' $B/off-$s.log.out | tail -3 | sed 's/^/  off: /'
        grep -h '^frame ' $B/on-$s.log.out | tail -3 | sed 's/^/  on:  /'
    done
    [ $fail = 0 ] && echo "store_bw_test: PASS" || { echo "store_bw_test: FAIL"; exit 1; }
    exit 0
fi
# mutants: each must fail its run (or differ from the off run's beats)
build off 0 0 0
run off 1 $B/off-m.log > /dev/null
mut() {  # mut NAME DEFINE WBLK LBLK BW_EARLY
    build m-$1 $3 $4 $5 $2
    r=$(run m-$1 1 $B/m-$1.log)
    if [ "${r#PASS}" != "$r" ] && cmp -s $B/off-m.log $B/m-$1.log; then echo "mutant $1 ($2) MISSED: $r"; fail=1
    else echo "mutant $1 ($2) caught: $r"; fi
}
mut pair STORE_PAIR_MUT 1 0 0          # the writer pairs an odd vertex record with the next (the block's 32 bytes start mid-pair)
mut lpair STORE_LPAIR_MUT 0 1 0        # the loader reads a polygon's last record as a pair
mut lpop STORE_LPOP_MUT 0 1 0          # the loader pops a record's chunk at its last word (as without LBLK): the pair's second record gets the first's
mut wkrp STORE_WKRP_MUT 1 0 0          # (the old mutant on the block path) the queue entry steps every word
mut arbn8 MRARB_BN8_MUT 1 1 0          # nds_mr_arb takes the store's block kind live, not from its grant
mut bwe PSRAM_BWE_MUT 1 0 1            # BW_EARLY: the request's kind only with the last word
[ $fail = 0 ] && echo "store_bw_test mutate: all caught" || { echo "store_bw_test mutate: MISSED"; exit 1; }
