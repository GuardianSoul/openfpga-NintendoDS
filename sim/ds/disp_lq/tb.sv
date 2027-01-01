// nds_disp at NDSPlay112's settings with the 3D layer's scroll (nds_l3d_xscroll), LQ (the line queue) 0 or 1, LQO and LQL (its next stages), LQH (which lines are given up): tb.cpp drives it
module tb_lq
    import gpu2d_pkg::*;
#(
    parameter bit LQ = 1, LQO = 0, LQL = 0, LQH = 0
) (
    input  logic        clk, rst, vram_wr, x230, skip, ff_on, ff_jump, ff_hold,
    output logic [12:0] hc_o,
    output logic        ff_ev, ff_late, lq_bh,
    input  logic        io_req, io_we,
    input  logic [3:0]  io_be,
    input  logic [12:2] io_addr,
    input  logic [31:0] io_wdata,
    input  logic [15:0] powcnt1,
    input  logic [3:0]  lcdc_ab,
    output logic [8:0]  vcount,
    output logic        line_start,
    output logic        dma_hblank, dma_hblank_m, dma_hb_wait,
    input  logic        dma_m_run, dma_m_pend, vwb_busy,
    output logic        vr_req,
    output logic [17:0] vr_blk,
    input  logic        vr_ack, vr_rvalid,
    input  logic [63:0] vr_rdata,
    output logic        cap_we,
    output logic [17:0] cap_addr,
    output logic [15:0] cap_data,
    input  logic        cap_ready,
    input  logic        pal_we, oam_we,
    input  logic [8:0]  po_waddr,
    input  logic [31:0] po_wdata,
    output logic        l3d_go,
    output logic [7:0]  l3d_line, l3d_ra,
    input  logic [31:0] l3d_rd,
    input  logic        l3d_next,
    output logic        px_valid, px_eng,
    output logic [7:0]  px_line, px_x,
    output logic [17:0] px_rgb,
    output logic        stat_late,
    input  logic        swap, px_full,
    output logic        px_swap,
    output logic        bg_on, obj_on, idle,
    input  logic [5:0]  mut,                // mutate.py: the planted bug that is on (0: none)
    input  logic        dbg                 // prints the state words as they go to the 2D engine, and the queue's steps
);
    blk_t blk;
    assign vr_blk = blk;
    wire [7:0]  ra;
    wire [31:0] rd;
    wire [8:0]  xo, xi;
    nds_disp #(.LQ(LQ), .LQO(LQO), .LQL(LQL), .LQH(LQH), .X230(1), .LBX(1), .OMQ(1), .PRQ(1), .RPR(1), .WYR(1), .LNC(1), .SWR(1), .WXR(1), .PALH(2'b11), .GLF(1), .RMP(1), .ORW(1), .OBW(1),
               .HBD(1), .VCM(1), .HBE(1), .AR_RAM(1), .OAM_CPU(1), .WST_RF(1), .TEX_IDXW(8), .MOSAIC(1), .CAPTURE(1), .TAG_MLAB(1), .HURRY_AT(1), .CBD(1), .SZR(1),
               .CBQ(1), .PFN(1), .WH_RAM(1), .WYZ(1), .PRD(1), .RDZ(1), .OTEX_IDXW(8), .OPFT(1), .CFL(1), .THASH(5), .EHASH(1), .WSPLIT(3), .VRL(16)) u (
        .clk, .rst, .vram_wr, .w_v(1'b0), .w_arm7(1'b0), .w_view(3'd0), .w_vis(6'd0), .w_pg(6'd0), .w_vbl(1'b0), .w_chg(vram_wr), .vw_v(1'b0), .vw_blk(18'd0),
        .x230, .x3d(xo), .l3d_x(xi), .l3d_next, .l3d_go, .l3d_line, .l3d_raddr(ra), .l3d_rdata(rd),
        .io_req, .io_cpu(1'b0), .io_we, .io_be, .io_addr, .io_wdata, .io_rdata(), .powcnt1, .lcdc_ab,
        .ff_jump, .ff_hold, .ff_skip(skip), .ff_on, .ff_ev, .ff_idle(idle), .ff_cap(), .ff_late, .lq_bh,
        .vcount, .line_start, .vs_act(), .vs_dc(), .irq_vblank(), .irq_hblank(), .irq_vcount(),
        .dma_vblank(), .dma_hblank, .dma_hblank_m, .dma_m_run, .dma_m_pend, .vwb_busy, .dma_hb_now(), .dma_hb_wait, .dma_dstart(), .dma_dstop(), .dma_mmstop(), .frame_start(),
        .vr_req, .vr_blk(blk), .vr_word(), .vr_ack, .vr_rvalid, .vr_rdata, .cap_we, .cap_addr, .cap_data, .cap_ready,
        .pal_we, .oam_we, .po_waddr, .po_wdata, .po_be(4'hF), .pal_cq(), .oam_cre(1'b0), .oam_cgnt(), .oam_cq(), .oam_cw(), .oam_chs(),
        .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .swap, .px_swap, .px_full, .eng_dark(2'b00), .stat_late, .hurry2d(), .hurry2d_a(),
        .diag_d_ev(), .diag_d_bgmax(), .diag_v_start(), .diag_v_stop(), .diag_l2d_v(), .diag_l2d_line());
    nds_l3d_xscroll #(.LN(1), .LQ(LQ)) xs (.clk, .rst, .rend_en(powcnt1[2]), .go(l3d_go), .io_req, .io_cpu(1'b0), .io_we, .io_be, .io_addr({11'd0, io_addr}), .io_wdata,
        .xo, .xi, .raddr(ra), .rdata(rd), .l3d_raddr(l3d_ra), .l3d_rdata(l3d_rd));
    always @(posedge clk) if (dbg && u.st_we) $display("W %0d %0d %0d %08x", vcount, u.st_eng, u.st_addr, u.st_data);
    always @(posedge clk) if (dbg && LQ) begin
        if (u.lq_go)  $display("G %0d.%0d BG of %0d: %0d wait, sb %0d, given up %0d", vcount, u.hc, u.lq_l, u.lq_n, u.lq_sb, u.lq_lt);
        if (u.lq_og)  $display("O %0d.%0d OBJ of %0d: %0d wait, so %0d, given up %0d", vcount, u.hc, u.lq_nx, u.lq_n, u.lq_so, u.lq_lo);
        if (u.lq_end) $display("E %0d.%0d %0d done", vcount, u.hc, u.lq_l);
        if (u.bg_start) $display("B %0d.%0d BG job %0d", vcount, u.hc, u.bg_eng);
        if (u.obj_start) $display("S %0d.%0d OBJ job %0d, line %0d", vcount, u.hc, u.ojobs_left == 2'd0, u.lq_nx);
        if (u.obj_done) $display("D %0d.%0d OBJ job done", vcount, u.hc);
    end
    always @(posedge clk) if (dbg && oam_we) $display("M %0d.%0d OAM %0d %08x", vcount, u.hc, po_waddr, po_wdata);
    always @(posedge clk) if (LQ && !rst && u.obj_start && u.lq_nx > 8'd191) $error("tb_lq: an OBJ job for line %0d", u.lq_nx);
    assign hc_o   = u.hc;
    assign bg_on  = u.bg_busy || u.bg_start;
    assign obj_on = u.obj_busy || u.obj_start || u.ojobs_left != 2'd0;
endmodule
