#!/usr/bin/env bash
# nds_psram SBW_EARLY (a burst write goes to the chips before its last word) on the card's settings: random single, 4- and 8-word writes
# and 4-, 8- and 16-word reads with random gaps (tb_bw.sv), the chips' reads held 0 to 5 clocks by WAIT.
#   sbe_test.sh [seeds] [reqs]    0, 1 and 2: every read word is the last one written, no word is taken by the chips less than two clk_mem
#                                 edges after it went in (nds_psram's own check), and both chips hold the same as with 0 at the end
#   sbe_test.sh mutate            planted bugs, each must be caught
#   sbe_test.sh margin            the words 1, 2, ... clk_sys late into bwd: from which on it is caught
set -euo pipefail
cd "$(dirname "$0")/../../.."
mode=check; case "${1:-}" in mutate|margin) mode=$1; shift;; esac
seeds=${1:-4}; reqs=${2:-6000}; o=build/sbe; mkdir -p $o
build() {   # build NAME EARLY FILE
    nice -n 10 tools/verilator-locked --binary --timing -O2 -j 4 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN \
        --top-module tb_bw -GSTREAM=1 -GCWF=1 -GBW_EARLY=1 -GSBW=1 -GSBW_LC=4 -GB16=1 -GSBW_EARLY=$2 --Mdir $o/$1 rtl/mem/psx_pq_psram.sv $3 \
        sim/phase1/cram_model.sv sim/phase1/sim_prims.sv sim/pocket/psram_eq/tb_h1_eq.sv sim/pocket/psram_eq/tb_bw.sv > $o/$1.log 2>&1 || { grep -m5 %Error $o/$1.log; exit 1; }
}
run() {     # run NAME SEED: 0 when it passes
    nice -n 10 timeout 15 $o/$1/Vtb_bw +seed=$2 +reqs=$reqs +cram_rwait=5 +dump=$o/$1-$2.mem > $o/$1-$2.out 2>&1 || true
    grep -q '^PASS' $o/$1-$2.out && ! grep -q ERROR $o/$1-$2.out
}
D=rtl/pocket/nds_psram.sv; rc=0
if [ $mode = check ]; then
    for e in 0 1 2; do build e$e $e $D; done
    for s in $(seq 1 $seeds); do for e in 0 1 2; do
        if run e$e $s; then r=pass; else r=FAIL; rc=1; fi
        sort $o/e$e-$s.mem > $o/x$e; cmp -s $o/x0 $o/x$e && m=same || { m=DIFFERENT; rc=1; }
        echo "SBW_EARLY $e seed $s: $r; chips' contents against 0: $m ($(wc -l < $o/x$e) half words); $(grep -h '^burst writes' $o/e$e-$s.out)"
    done; done
    grep -h '^PASS' $o/e2-1.out | cut -c1-200
    [ $rc = 0 ] && echo "sbe_test: PASS" || echo "sbe_test: FAIL"; exit $rc
fi
# mut NAME EARLY WHAT OLD NEW [OLD NEW ...]
mut() {
    local n=$1 e=$2 w=$3 c=0 s; shift 3
    [ -z "${ONLY:-}" ] || [ "$n" = "$ONLY" ] || return 0        # (ONLY=NAME: one of them)
    python3 - "$D" "$o/$n.sv" "$@" <<'P'
import sys
s = open(sys.argv[1]).read(); a = sys.argv[3:]
for x, y in zip(a[::2], a[1::2]):
    assert s.count(x) == 1, (s.count(x), x); s = s.replace(x, y)
open(sys.argv[2], 'w').write(s)
P
    build m-$n $e $o/$n.sv
    for s in 1 2 3; do run m-$n $s && sort $o/m-$n-$s.mem | cmp -s - $o/ref$s || c=$((c + 1)); done
    echo "SBW_EARLY $e, $w: $([ $c = 0 ] && echo "not caught" || echo "caught, $c of 3 seeds") | $(grep -h -m1 -E 'ERROR|FAIL|no answer' $o/m-$n-1.out | cut -c1-130) | $(grep -h '^burst' $o/m-$n-1.out | grep -o 'least.*')"
    rm -rf $o/m-$n $o/m-$n-*.mem
}
stall() {   # stall EARLY N: the words stop for N clocks before the fourth
    mut stall$1-$2 $1 "the words stop for $2 clocks before the fourth" \
        "    assign s_wnext = BW != 0 && bw_c;" "    reg [3:0] st_n = 0; wire st_h = bw_c && bw_k == 3'd3 && st_n != 4'd$2; always @(posedge clk_sys) st_n <= st_h ? st_n + 4'd1 : bw_c && bw_k == 3'd3 ? 4'd0 : st_n;
    assign s_wnext = BW != 0 && bw_c && !st_h;" \
        "            if (bw_c) begin
                bw_k <= bw_k + 1'b1;" "            if (bw_c && !st_h) begin
                bw_k <= bw_k + 1'b1;" \
        "(bw_c || bw_ww)) bwd" "(bw_c && !st_h || bw_ww)) bwd" "        if (bw_c) begin sb_t" "        if (bw_c && !st_h) begin sb_t"
}
build e0 0 $D; for s in 1 2 3; do run e0 $s; sort $o/e0-$s.mem > $o/ref$s; done
if [ $mode = margin ]; then stall 0 12; for e in 1 2; do for n in 1 2 3; do stall $e $n; done; done; exit 0; fi
for e in 1 2; do
    mut idx$e $e "the chips take each word one too early" "assign sw_kn = SB != 0 ? swk + {2'b00, sws} : 3'd0;" "assign sw_kn = SB != 0 ? swk + {2'b00, sws} + 3'd1 : 3'd0;"
    stall $e 8
done
mut kind 1 "the request's kind only with the last word" "\`ifdef PSRAM_BWE_MUT" "\`ifndef PSRAM_BWE_MUT"
mut kind2 2 "the request's kind missing" "b_write <= 1'b1; b_n8 <= 1'b0; b_n8w <= 1'b1; b_be <= 4'hF; b_sbw <= 1'b1;" "b_write <= 1'b1; b_n8 <= 1'b0; b_n8w <= 1'b1; b_be <= 4'hF;"
mut len 2 "a 4-word write's length taken from the one before" "b_w4 <= s_w4;" "b_w4 <= s_w4; b_w4o <= b_w4;" "req_w4 <= BW != 0 && b_w4;" "req_w4 <= BW != 0 && b_w4o;" "    reg b_w4 = 0; " "    reg b_w4o = 0; reg b_w4 = 0; "
mut lat 1 "the chips' first word two clocks after the address" "4'(SBW_LC + 1)" "4'(3)"
mut go 2 "started twice" "bw_go = SBE == 2 ? 1'b0 :" "bw_go = SBE == 2 ? bw_k == bw_last :"
