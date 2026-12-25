#!/usr/bin/env bash
# nds_psram with SBW_EARLY 0 (the default) against REF's nds_psram, formally, as psb_eq.sh does it (Yosys equiv_make / equiv_simple /
# equiv_induct / equiv_status -assert, both chip sequencers flattened) at the card's settings: SBW at latency code 4, B16. Then SBW_EARLY 1
# and 2 and a planted bug, which must not be proven equal.
#   sbe_eq.sh [REF=3f721975f]
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
ref=${1:-3f721975f}; out=build/sbe_eq; rm -rf $out; mkdir -p $out
fix() { sed -E 's/^(\s*localparam integer ADV_CYCLE_COUNT =).*$/\1 1;/; s/^(\s*localparam integer ADDR_HOLD_AFTER_ADV_CYCLE_COUNT =).*$/\1 1;/;
            s/^(\s*localparam integer DATA_AFTER_ADDR_UNLATCH_CYCLE_COUNT =).*$/\1 1;/; s/^(\s*localparam integer TOTAL_WRITE_CYCLE_COUNT =).*$/\1 8;/; s/^(\s*localparam \[13:0\] LI_END =).*$/\1 14\x27d1;/'; }   # (LI_END: INIT_LFSR's, off here; Yosys takes minutes over its loops)
git show "$ref:rtl/pocket/nds_psram.sv" | sed -E 's/\bmodule nds_psram\b/module gold_nds_psram/; s/\bnds_pq_psram2\b/gold_nds_pq_psram2/g;
    s/\bmodule nds_pq_cap\b/module gold_nds_pq_cap/; s/\bnds_pq_cap (chip[01])/gold_nds_pq_cap \1/g' | fix > $out/gold.sv
fix < rtl/pocket/nds_psram.sv > $out/gate.sv
python3 - $out <<'P'
import sys
io = [('input wire', '', 'clk_sys clk_mem reset_sys reset_mem s_req s_we s_n8 s_n16 s_w4 cram0_wait cram1_wait'), ('input wire', '[23:0]', 's_addr'), ('input wire', '[31:0]', 's_wdata'),
      ('input wire', '[3:0]', 's_be'), ('output wire', '', 'initialized s_ack s_rvalid s_wnext chip_clk_en cram0_adv_n cram1_adv_n cram0_cre cram1_cre cram0_ce0_n cram0_ce1_n '
      'cram1_ce0_n cram1_ce1_n cram0_oe_n cram1_oe_n cram0_we_n cram1_we_n cram0_ub_n cram0_lb_n cram1_ub_n cram1_lb_n'), ('output wire', '[31:0]', 's_rdata'),
      ('output wire', '[21:16]', 'cram0_a cram1_a'), ('inout wire', '[15:0]', 'cram0_dq cram1_dq')]
ports = ', '.join(f'{d} {w} {n}' for d, w, ns in io for n in ns.split()); conn = ', '.join(f'.{n}({n})' for _, _, ns in io for n in ns.split())
par = '.B8(1), .BW(1), .BW_EARLY(1), .STREAM(1), .CWF(1), .FE_RD(FE), .SBW(1), .SBW_LC(4), .B16(1), .T_INIT(200)'
f = open(sys.argv[1] + '/wrap.sv', 'w')
f.write(f"module gold_w #(parameter integer FE = 0, E = 0) ({ports});\n gold_nds_psram #({par}) psram ({conn}, .s_cfg(1'b0), .s_sbw(1'b0));\nendmodule\n")
f.write(f"module gate_w #(parameter integer FE = 0, E = 0) ({ports});\n nds_psram #({par}, .SBW_EARLY(E)) psram ({conn}, .s_cfg(1'b0), .s_sbw(1'b0));\nendmodule\n")
P
eq() {   # eq NAME GATE FE E
    cat > $out/$1.ys <<Y
read_verilog -sv -DSYNTHESIS -DALTERA_RESERVED_QIS $out/gold.sv
read_verilog -sv -DSYNTHESIS -DALTERA_RESERVED_QIS $2
read_verilog -sv $out/wrap.sv
chparam -set FE $3 -set E $4 gold_w gate_w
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
Y
    nice -n 10 timeout 1200 yosys -q -l $out/$1.log $out/$1.ys > /dev/null 2>&1
}
n() { grep -oE 'Of those cells [0-9]+ are proven[^.]*' $out/$1.log | tail -1; }
rc=0
for fe in 0 1; do if eq card$fe $out/gate.sv $fe 0; then echo "SBW_EARLY 0, FE_RD $fe, against $(git rev-parse --short $ref): proven ($(n card$fe))"; else echo "SBW_EARLY 0, FE_RD $fe: NOT proven: $(n card$fe) $(grep -m1 ERROR $out/card$fe.log)"; rc=1; fi; done
for e in 1 2; do if eq e$e $out/gate.sv 0 $e; then echo "SBW_EARLY $e: proven equal, so the check sees nothing"; rc=1; else echo "SBW_EARLY $e: not equal, as it must be ($(n e$e))"; fi; done
sed "s/: bw_k == bw_last;/: bw_k == bw_last - 3'd1;/" $out/gate.sv > $out/mut.sv; ! cmp -s $out/gate.sv $out/mut.sv
if eq mut $out/mut.sv 0 0; then echo "planted bug (the start a word early at SBW_EARLY 0): MISSED"; rc=1; else echo "planted bug (the start a word early at SBW_EARLY 0): caught"; fi
exit $rc
