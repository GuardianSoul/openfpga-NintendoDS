#!/usr/bin/env bash
# nds_psram B8 + BW (block writes) against a shadow memory (tb_bw.sv).
#   bw_test.sh [seeds] [reqs]        bw_test.sh mutate [seeds] [reqs]   (planted faults must fail; env ONLY="11 12": these)
# env: STREAM, CWF (block reads from their word, as the card), BW_EARLY (the chips start on a block's first word),
# SBW (nds_psram SBW: block writes as synchronous bursts at LC 6, write latency 7; the chips modelled as the Pocket's, W_ADJ 1);
# a seed passes when the tb says PASS and nds_psram printed no ERROR (its BW_EARLY word-order check)
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
mode=check; [ "${1:-}" = mutate ] && { mode=mutate; shift; }
seeds=${1:-8}; reqs=${2:-3000}
out=build/bw_test${OUT_SFX:-}; rm -rf "$out"; mkdir -p "$out"
run() {   # run DIR DUT [DEFINE]
    nice -n 10 tools/verilator-locked --binary --timing -O2 -j 3 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN \
        --top-module tb_bw -GSTREAM=${STREAM:-0} -GCWF=${CWF:-0} -GBW_EARLY=${BW_EARLY:-0} -GSBW=${SBW:-0} -GB16=${B16:-0} -GSBW_LC=${SBW_LC:-6} ${3:+-D$3} --Mdir "$1/obj" \
        rtl/mem/psx_pq_psram.sv "$2" sim/phase1/cram_model.sv sim/phase1/sim_prims.sv \
        sim/pocket/psram_eq/tb_h1_eq.sv sim/pocket/psram_eq/tb_bw.sv > "$1/build.log" 2>&1 \
        || { grep -E "%Error" "$1/build.log" | head >&2; echo 0; return; }
    local pass=0
    for s in $(seq 1 "$seeds"); do
        nice -n 10 timeout 600 "$1/obj/Vtb_bw" +seed=$s +reqs=$reqs > "$1/seed$s.log" 2>&1 || true
        grep -E "^(PASS|FAIL)|^  |ERROR" "$1/seed$s.log" | tail -3 >> "$1/runs.log" || true
        grep -q '^PASS' "$1/seed$s.log" && ! grep -q ERROR "$1/seed$s.log" && pass=$((pass + 1)) || true
    done
    echo $pass
}
if [ $mode = check ]; then
    p=$(run "$out" rtl/pocket/nds_psram.sv); tail -2 "$out/runs.log"
    echo "bw_test (STREAM ${STREAM:-0} CWF ${CWF:-0} BW_EARLY ${BW_EARLY:-0} SBW ${SBW:-0}): $p/$seeds PASS"; [ "$p" = "$seeds" ]; exit
fi
verdict() { if [ "$2" = "$seeds" ]; then echo "mutant $1 MISSED"; else echo "mutant $1 caught ($((seeds - $2))/$seeds seeds fail)"; fi; }
ONLY=${ONLY:-}
mut() {   # mut N OLD NEW: a text mutant of nds_psram.sv
    [ -z "$ONLY" ] || [[ " $ONLY " == *" $1 "* ]] || return 0
    mkdir -p "$out/m$1"; python3 -c "import sys; p=sys.argv[1]; s=open(p).read(); assert s.count(sys.argv[2])==1, 'mutant $1 not applied'; open(sys.argv[4],'w').write(s.replace(sys.argv[2], sys.argv[3]))" \
        rtl/pocket/nds_psram.sv "$2" "$3" "$out/m$1/dut.sv"
    verdict "$1" "$(run "$out/m$1" "$out/m$1/dut.sv")"
}
mutd() {  # mutd N DEFINE: a mutant behind `ifdef DEFINE in nds_psram.sv
    [ -z "$ONLY" ] || [[ " $ONLY " == *" $1 "* ]] || return 0
    mkdir -p "$out/m$1"; verdict "$1 ($2)" "$(run "$out/m$1" rtl/pocket/nds_psram.sv "$2")"
}
mut 1 "if (req_n8w && wi != {!req_w4, 2'b11}) begin wi <= wi + 3'd1; state <= WR; end" "if (req_n8w && wi != {!req_w4, 2'b10}) begin wi <= wi + 3'd1; state <= WR; end"
mut 2 "bw_k <= bw_k + 1'b1;" "bw_k <= bw_k + 3'd2;"
[ "${STREAM:-0}" != 0 ] && mut 3 "            if (strm && tot != wc_b) begin" "            if (strm) begin"   # (STREAM's own path)
# the 16-byte block writes (s_w4): 8 chip writes for 4 words; the record's half of the 32 bytes lost
mut 4 "if (req_n8w && wi != {!req_w4, 2'b11}) begin wi <= wi + 3'd1; state <= WR; end" "if (req_n8w && wi != 3'd7) begin wi <= wi + 3'd1; state <= WR; end"
mut 5 "req_n8w ? {wi[2] | b_word[2], wi[1:0]} : b_word[2:0]" "req_n8w ? wi : b_word[2:0]"
# a word write's word read from bwd[1] (BW: word writes go through bwd[0] too, no b_wdata)
mutd 8 PSRAM_BWW_MUT
# a block read after a block write keeps b_n8w (only with CWF: its burst starts at wi, not its word)
[ "${CWF:-0}" != 0 ] && mutd 6 PSRAM_BWR_MUT
# BW_EARLY: the request's kind only with the last word (the mem side reads the previous request's)
[ "${BW_EARLY:-0}" != 0 ] && mutd 7 PSRAM_BWE_MUT
# SBW: the burst's words a word late; the write latency at LC (the Pocket's chips write at LC + 1)
[ "${SBW:-0}" != 0 ] && mutd 9 PSRAM_SWQ_MUT
[ "${SBW:-0}" != 0 ] && mut 10 ".wlat(PSB != 0 ? wlat_rt : 4'(SBW_LC + 1))" ".wlat(PSB != 0 ? wlat_rt : 4'(SBW_LC))"
# B16: the second burst from the first's line; a 64-byte read starting at its word
[ "${B16:-0}" != 0 ] && mut 11 "b_word[3] | (B16 != 0 && sec)" "b_word[3]"
[ "${B16:-0}" != 0 ] && mut 12 "B16 != 0 && s_n16 ? {s_addr[BWW-1:4], 4'b0000}" "B16 != 0 && s_n16 ? {s_addr[BWW-1:4], 1'b0, s_addr[2:0]}"
true
