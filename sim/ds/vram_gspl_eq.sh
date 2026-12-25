#!/bin/bash
# sim/ds/vram_gspl_eq.sh OLD_REF [MUTANT]   nds_blk_arb and nds_vram together with VR_GSPL (three resolvers, the requests choose
# between the answers) are OLD_REF's, by induction (Yosys), at the card's parameters. Taken as given, and checked by nds_vram's
# $error in simulation: the 3D side asks only for SP_TEX and SP_TPAL blocks, the 2D side never does. Mutants: VRAM_GSPLA_MUT, VRAM_GSPLP_MUT
set -uo pipefail; cd "$(dirname "$0")/../.."
Y=build/tools/oss-cad-suite/bin/yosys; ref=$1; mut=${2:-}; O=build/gspl/eq$mut; mkdir -p "$O"
F="rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/ds/nds_blk_arb.sv rtl/ds/nds_vram.sv"
P=".WQ_FE(1'b1), .CAP_CHAIN(1'b1), .VR_POST(1'b1), .VR_RDB(1'b1), .VR_PASS(1'b1), .VR_WB(1'b1), .VR_WBQ(16), .VR_HITB(1'b1), .VR_HPAIR(1'b1), .VR_CWF(1'b1), .VR_YIELD(1'b1), .VR_PDRAIN(1'b1), .PDW(9), .VR_PF(1'b1), .VR_PFS(1'b1), .VR_PH(1'b1), .RB_M10K(1'b1), .VR_RFIX(3), .VR_BF(4), .VR_HB(1'b1), .G2D_CWF(1'b0)"      # (core_top_ds, 2026-12-22)
top() { cat <<X
module pair import gpu2d_pkg::*; (input logic clk, rst, input logic [71:0] vramcnt, input logic c_req, c_cpu, c_dma, c_we, input logic [23:2] c_addr, input logic [3:0] c_be, input logic [31:0] c_wdata,
  output logic c_ack, output logic [31:0] c_rdata, input logic a_req, a_hurry, input logic [2:0] a_sp, input logic [14:0] a_bl, input logic [1:0] a_word, input logic b_req, b_pal, b_half, input logic [13:0] b_bl, input logic [1:0] b_word,
  output logic a_ack, a_rvalid, b_ack, b_rvalid, output logic [63:0] g_rdata, input logic cap_we, input logic [17:0] cap_addr, input logic [15:0] cap_data, output logic cap_ready, cw_valid, output logic [23:0] cw_addr, output logic [31:0] cw_data,
  output logic [1:0] cw_he, input logic cw_ack, cw_drained, input logic [8:0] cw_fill, cw_pcnt, input logic sv_req, sv_we, input logic [20:2] sv_addr, input logic [3:0] sv_be, input logic [31:0] sv_wdata, output logic sv_ack, output logic [31:0] sv_rdata,
  output logic vm_req, vm_we, vm_blk, vm_half, vm_tex, output logic [20:2] vm_addr, output logic [3:0] vm_be, output logic [31:0] vm_wdata, input logic vm_ack, vm_rvalid, input logic [31:0] vm_rdata, output logic wb_busy);
  wire blk_t a_blk = {a_sp[2] ? SP_LCDC : a_sp, a_bl}, b_blk = {b_pal ? SP_TPAL : SP_TEX, 1'b0, b_bl};
  wire g_req, g_half, g_ack, g_rvalid; blk_t g_blk; wire [1:0] g_word;
  $1
  nds_blk_arb #(.TXF(1)) u_arb (.clk, .rst, .a_req, .a_hurry, .a_blk, .a_word, .b_half, .b_word, .a_ack, .a_rvalid, .b_req, .b_blk, .b_ack, .b_rvalid, .g_req, .g_blk, .g_half, .g_word, $2 .g_ack, .g_rvalid);
  nds_vram #($P $3) u_vram (.clk, .rst, .vramcnt, .c_req, .c_cpu, .c_dma, .c_we, .c_addr, .c_be, .c_wdata, .c_ack, .c_wack(), .c_rdata, .g_req, .g_blk, .g_half, .g_word, $4 .g_ack, .g_rvalid, .g_rdata, .cap_we, .cap_addr, .cap_data, .cap_ready,
    .cw_valid, .cw_addr, .cw_data, .cw_he, .cw_ack, .cw_drained, .cw_fill, .cw_pcnt, .sv_req, .sv_we, .sv_addr, .sv_be, .sv_wdata, .sv_ack, .sv_rdata, .vm_req, .vm_we, .vm_blk, .vm_half, .vm_tex, .vm_addr, .vm_be, .vm_wdata, .vm_ack, .vm_rvalid, .vm_rdata,
    .vramstat(), .wb_busy, .vis_v(), .vis_cpu(), .vis_addr());
endmodule
X
}
top "" "" "" "" > "$O/gold_top.sv"; top "wire b_sel;" ".b_sel," ", .VR_GSPL(1'b1)" ".g_a(a_req), .g_b(b_sel), .g_ablk(a_blk), .g_bblk(b_blk)," > "$O/gate_top.sv"
old=; new=; for f in $F; do b=$(basename $f); git show "$ref:$f" | sed 's/\$error(/$display(/; s/\$fatal(1, /$display(/' > "$O/old_$b"; sed 's/\$error(/$display(/; s/\$fatal(1, /$display(/' "$f" > "$O/new_$b"; old+=" $O/old_$b"; new+=" $O/new_$b"; done
sl="read_slang -DSYNTHESIS --top pair --allow-use-before-declare"; pre="hierarchy -top pair; proc; delete */t:\$print */t:\$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge"
cat > "$O/eq.ys" <<X
plugin -i slang
$sl$old $O/gold_top.sv
$pre
rename pair gold
design -stash gold
$sl ${mut:+-D$mut}$new $O/gate_top.sv
$pre
rename pair gate
design -stash gate
design -copy-from gold -as gold gold
design -copy-from gate -as gate gate
equiv_make gold gate eq
hierarchy -top eq
opt_clean
equiv_struct
equiv_simple -undef
equiv_induct -undef
equiv_status
X
timeout 1500 nice -n 10 $Y -q -l "$O/eq.log" "$O/eq.ys" > "$O/eq.out" 2>&1; echo "arbiter and nds_vram ${mut:-VR_GSPL}: rc $? $(grep -hE "Of those|ERROR|total of [0-9]+ unproven" "$O/eq.log" "$O/eq.out" | sort -u | head -3 | tr '\n' ' ')"
