// nds_disp: DISPSTAT written every clock, by both CPUs in turn, with its IRQ enables. The raster's flags (bits 2:0) must follow
// VCOUNT all the same, each CPU gets one VBlank and one VCOUNT IRQ a frame, and the writable bits hold what was written last.
// +define+DISP_DSTAT_MUT: the write puts the read-only bits back as they were a clock ago (sim/ds/wr_race_test.sh)
`timescale 1ns/1ps
`ifndef TB_VCM
 `define TB_VCM 0
`endif
module tb_dstat;
    reg clk = 0; always #1 clk = !clk;
    reg rst = 1;
    reg io_req = 0, io_cpu = 0; reg [31:0] io_wdata = 0;
    wire [8:0] vcount; wire line_start;
    wire [1:0] irq_vblank, irq_hblank, irq_vcount;
    nds_disp #(.VCM(`TB_VCM), .HBD(1), .TEX_IDXW(7), .OTEX_IDXW(8)) d (.clk, .rst, .vram_wr(1'b0), .w_v(1'b0), .w_vis(6'd0), .w_arm7(1'b0), .w_vbl(1'b0), .w_chg(1'b0), .w_view(3'd0),
        .io_req, .io_cpu, .io_we(1'b1), .io_be(4'h3), .io_addr(11'h001), .io_wdata, .powcnt1(16'h8203), .lcdc_ab(4'd0),
        .vcount, .line_start, .irq_vblank, .irq_hblank, .irq_vcount, .vr_ack(1'b0), .vr_rvalid(1'b0), .vr_rdata(64'd0), .l3d_rdata('0),
        .cap_ready(1'b1), .pal_we(1'b0), .oam_we(1'b0), .po_waddr(9'd0), .po_wdata(32'd0), .po_be(4'd0), .oam_cre(1'b0));
    int nv[2], nm[2], nh[2], bad = 0, frames = 0, n = 0;
    localparam logic [15:0] W = 16'h6438;          // VCOUNT match 100, the three IRQ enables
    reg [8:0] lv = 0; reg [3:0] st = 0;
    always @(posedge clk) begin
        #0.1;
        if (n == 8) rst = 0;
        n = n + 1; io_req = !rst; io_cpu = n[0]; io_wdata = {16'd0, W};
    end
    always @(negedge clk) if (!rst && n > 20) begin
        for (int c = 0; c < 2; c++) begin nv[c] += irq_vblank[c]; nm[c] += irq_vcount[c]; nh[c] += irq_hblank[c]; end
        st <= vcount != lv ? 4'd0 : st == 4'd15 ? st : st + 4'd1; lv <= vcount;
        if (vcount == 0 && lv == 262) begin
            if (frames != 0) for (int c = 0; c < 2; c++) if (nv[c] != 1 || nm[c] != 1 || nh[c] != 263) begin
                bad++; if (bad < 6) $display("BAD frame %0d CPU %0d: VBlank IRQs %0d, VCOUNT %0d, HBlank %0d", frames, c, nv[c], nm[c], nh[c]);
            end
            nv = '{0, 0}; nm = '{0, 0}; nh = '{0, 0}; frames = frames + 1;
            if (frames == 4) begin $display("%s: %0d bad", bad == 0 ? "PASS" : "FAIL", bad); $finish; end
        end
        if (st == 4'd10 && frames != 0) for (int c = 0; c < 2; c++)
            if (d.dstat[c][0] != (vcount >= 192 && vcount != 262) || d.dstat[c][2] != (vcount == 100) || {d.dstat[c][15:7], d.dstat[c][5:3]} != {W[15:7], W[5:3]}) begin
                bad++; if (bad < 6) $display("BAD line %0d CPU %0d: DISPSTAT %h", vcount, c, d.dstat[c]);
            end
    end
endmodule
