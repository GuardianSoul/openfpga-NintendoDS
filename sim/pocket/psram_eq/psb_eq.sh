#!/usr/bin/env bash
# nds_psram with PSB = 0 (the default) against REF's nds_psram, formally (Yosys equiv_make / equiv_simple -seq 5 /
# equiv_induct -seq 5 / equiv_status -assert), whole module with its two chip sequencers flattened, at several
# parameter sets (the card's: B8 BW BW_EARLY STREAM CWF FE_RD; the defaults; B8 + STREAM). The new ports are tied as
# core_top_ds ties them without PSB (s_cfg, s_sbw 0) and the new outputs (s_done, s_mclk, s_to) must be constant 0.
# The clock's cycle counts are fixed at the card's 100.54 MHz in both copies (Yosys turns a real parameter into a
# string). Then mutants of the shared path, each must fail.
#   psb_eq.sh [REF=044f83d40]
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
ref=${1:-044f83d40}
out=${PSB_EQ_WORK:-build/psb_eq}; rm -rf "$out"; mkdir -p "$out"
fix() {   # the cycle counts at 100.54 MHz (psx_pq_psram's CEIL: 1, 1, 1, 8)
    sed -E 's/^(\s*localparam integer ADV_CYCLE_COUNT =).*$/\1 1;/; s/^(\s*localparam integer ADDR_HOLD_AFTER_ADV_CYCLE_COUNT =).*$/\1 1;/;
            s/^(\s*localparam integer DATA_AFTER_ADDR_UNLATCH_CYCLE_COUNT =).*$/\1 1;/; s/^(\s*localparam integer TOTAL_WRITE_CYCLE_COUNT =).*$/\1 8;/'
}
git show "$ref:rtl/pocket/nds_psram.sv" | sed -E 's/\bmodule nds_psram\b/module gold_nds_psram/; s/\bnds_pq_psram2\b/gold_nds_pq_psram2/g;
    s/\bmodule nds_pq_cap\b/module gold_nds_pq_cap/; s/\bnds_pq_cap (chip[01])/gold_nds_pq_cap \1/g' | fix > "$out/gold.sv"
ports='input wire clk_sys, clk_mem, reset_sys, reset_mem, output wire initialized,
    input wire s_req, s_we, input wire [23:0] s_addr, input wire [31:0] s_wdata, input wire [3:0] s_be,
    output wire s_ack, s_rvalid, output wire [31:0] s_rdata, input wire s_n8, s_w4, output wire s_wnext, chip_clk_en,
    output wire [21:16] cram0_a, cram1_a, inout wire [15:0] cram0_dq, cram1_dq, input wire cram0_wait, cram1_wait,
    output wire cram0_adv_n, cram1_adv_n, cram0_cre, cram1_cre, cram0_ce0_n, cram0_ce1_n, cram1_ce0_n, cram1_ce1_n,
    output wire cram0_oe_n, cram1_oe_n, cram0_we_n, cram1_we_n, cram0_ub_n, cram0_lb_n, cram1_ub_n, cram1_lb_n,
    output wire new_outs_nonzero'
conn='.clk_sys, .clk_mem, .reset_sys, .reset_mem, .initialized, .s_req, .s_we, .s_addr, .s_wdata, .s_be, .s_ack, .s_rvalid,
        .s_rdata, .s_n8, .s_w4, .s_wnext, .chip_clk_en, .cram0_a, .cram1_a, .cram0_dq, .cram1_dq, .cram0_wait, .cram1_wait,
        .cram0_adv_n, .cram1_adv_n, .cram0_cre, .cram1_cre, .cram0_ce0_n, .cram0_ce1_n, .cram1_ce0_n, .cram1_ce1_n,
        .cram0_oe_n, .cram1_oe_n, .cram0_we_n, .cram1_we_n, .cram0_ub_n, .cram0_lb_n, .cram1_ub_n, .cram1_lb_n'
pars='parameter integer B8 = 0, BW = 0, BW_EARLY = 0, STREAM = 0, CWF = 0, FE_RD = 0'
pass='.B8(B8), .BW(BW), .BW_EARLY(BW_EARLY), .STREAM(STREAM), .CWF(CWF), .FE_RD(FE_RD)'
cat > "$out/wrap.sv" <<EOF
module gold_w #($pars) ($ports);
    gold_nds_psram #($pass) psram ($conn);
    assign new_outs_nonzero = 1'b0;
endmodule
module gate_w #($pars) ($ports);
    wire s_done; wire [7:0] s_mclk; wire [1:0] s_to;
    nds_psram #($pass) psram ($conn, .s_cfg(1'b0), .s_sbw(1'b0), .s_done, .s_mclk, .s_to);
    assign new_outs_nonzero = s_done || s_mclk != 8'd0 || s_to != 2'd0;
endmodule
EOF
eq() {   # eq NAME GATE_FILE "chparam settings": 0 when proven
    cat > "$out/$1.ys" <<EOF
read_verilog -sv -DSYNTHESIS $out/gold.sv
read_verilog -sv -DSYNTHESIS $2
read_verilog -sv $out/wrap.sv
chparam $3 gold_w gate_w
hierarchy -check
proc
flatten gold_w gate_w
tribuf -formal
opt_clean
memory_map
opt -fast
equiv_make gold_w gate_w equiv
hierarchy -top equiv
equiv_simple -seq 5
equiv_induct -seq 5
equiv_status -assert
EOF
    nice -n 10 timeout 1800 yosys -q -l "$out/$1.log" "$out/$1.ys" > /dev/null 2>&1
}
fix < rtl/pocket/nds_psram.sv > "$out/gate.sv"
rc=0
for cfg in "card:-set B8 1 -set BW 1 -set BW_EARLY 1 -set STREAM 1 -set CWF 1 -set FE_RD 1" "defaults:-set B8 0" \
           "b8stream:-set B8 1 -set STREAM 1" "bw:-set B8 1 -set BW 1 -set CWF 1"; do
    name=${cfg%%:*}
    if eq "$name" "$out/gate.sv" "${cfg#*:}"; then
        echo "psb_eq $name against $(git rev-parse --short "$ref"): proven ($(grep -oE 'Of those cells [0-9]+ are proven' "$out/$name.log" | grep -oE '[0-9]+') \$equiv cells)"
    else echo "psb_eq $name: NOT proven ($(grep -E 'unproven|ERROR' "$out/$name.log" | tail -1))"; rc=1; fi
done
# mutants of the path PSB = 0 keeps: each must leave the card's equivalence unproven
mut() {   # mut N OLD NEW
    python3 -c "import sys; s=open(sys.argv[1]).read(); assert s.count(sys.argv[2])==1, 'mutant $1 text'; open(sys.argv[4],'w').write(s.replace(sys.argv[2], sys.argv[3]))" \
        "$out/gate.sv" "$2" "$3" "$out/m$1.sv"
    if eq "m$1" "$out/m$1.sv" "-set B8 1 -set BW 1 -set BW_EARLY 1 -set STREAM 1 -set CWF 1 -set FE_RD 1"; then
        echo "mutant $1: MISSED"; rc=1; else echo "mutant $1: caught"; fi
}
mut 1 "wire bw_go = BW_EARLY != 0 && !(SBP && b_sbwc)" "wire bw_go = BW_EARLY == 0 && !(SBP && b_sbwc)"
mut 2 "{PSB != 0 ? b_word[BWW-1] : 1'b0, b_word[20:3]" "{b_word[BWW-1], b_word[20:3]"
mut 3 "        .sync_burst_en(burst_en), .sync_burst_len(req_n8 || (SBP && req_sbw && !req_w4) ? 3'd7 : 3'd3)," \
      "        .sync_burst_en(burst_en), .sync_burst_len(req_n8 || (req_w4) ? 3'd7 : 3'd3),"
mut 4 "                if (filled < have) filled <= filled + 1'b1;" "                if (filled < have) filled <= filled + 1'b1 + 4'(PSB == 0 && filled == 4'd2);"
exit $rc
