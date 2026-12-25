#!/usr/bin/env python3
# srb_eq.py > tb.sv: nds_top's block that picks a late 3D frame's screen (sr_*), taken from the source as it is, once with TSP_2D 0 and
# once with 64, on the same random swaps, frame starts, lines and resets: disp_swap must be the same on every clock.
import re
s = open('rtl/ds/nds_top.sv').read()
a = s.index("    logic [2:0] sr_fc; "); b = s.index("`ifndef ALTERA_RESERVED_QIS\n    // +srmon")
blk = s[a:b]
i = blk.index("    // the backlights:"); j = blk.index("    assign disp_swap ="); blk = blk[:i] + blk[j:]     # (eng_dark's part left out)
print("""module sr_dut #(parameter int TSP_2D = 0, parameter int G3D_SWROUTE = 1) (input logic clk, rst, line_start, input logic [8:0] vcount,
    input logic [15:0] powcnt1, input logic g3_swtake, g3_swdone, g3_frgo, output logic disp_swap, output logic late);
""" + blk + """    assign late = sr_fl;
endmodule
module tb_srb;
    logic clk = 0, rst = 1; always #5 clk = !clk;
    logic line_start = 0, tk = 0, dn = 0, go = 0; logic [8:0] vcount = 0; logic [15:0] pw = 0; wire sa, sb, la, lb;
    sr_dut #(.TSP_2D(0)) a (.clk, .rst, .line_start, .vcount, .powcnt1(pw), .g3_swtake(tk), .g3_swdone(dn), .g3_frgo(go), .disp_swap(sa), .late(la));
    sr_dut #(.TSP_2D(64)) b (.clk, .rst, .line_start, .vcount, .powcnt1(pw), .g3_swtake(tk), .g3_swdone(dn), .g3_frgo(go), .disp_swap(sb), .late(lb));
    int seed = 1, errs = 0, nl = 0, nr = 0, nf = 0, i;
    initial begin
        void'($value$plusargs("seed=%d", seed)); void'($urandom(seed));
        for (i = 0; i < 3000000; i++) begin
            @(negedge clk);
            if (sa !== sb || la !== lb) begin errs++; if (errs < 5) $display("clock %0d: bit %b, not %b (late %b)", i, sb, sa, la); end
            if (la) nl++;
            rst = i < 5 || $urandom % 4000 == 0; if (rst) nr++;
            line_start = $urandom % 4 == 0; vcount = $urandom % 5 == 0 ? 9'd0 : 9'($urandom); if (line_start && vcount == 0) nf++;
            if ($urandom % 9 == 0) pw = 16'($urandom);
            tk = $urandom % 25 == 0; dn = $urandom % 25 == 0; go = $urandom % 25 == 0;
        end
        $display("srb: %0d frames, %0d clocks with a late frame, %0d reset clocks, %0d differences %s", nf, nl, nr, errs, errs == 0 ? "PASS" : "FAIL"); $finish;
    end
endmodule""")
