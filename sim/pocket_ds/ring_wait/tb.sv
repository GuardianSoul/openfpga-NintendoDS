// The 3D line's way to the display against everything else on the SDRAM bus: the real nds_g3d_ring, nds_sdram_bus, nds_sdram_mc, ports and
// write FIFO at the card's settings (core_top_ds of rel060-src), the glue as in core_top_ds, the chip model. The other clients are made up here,
// each with a rate of its own (plusargs). Printed: a line's margin (from complete in the ring's read buffer to its composition) as the
// core's "g3dmargin delivery", the capture's and the bottom screen's time for their line. Every line there on time is read back and compared.
//   CAPF: a word of nds_vram's that waits (1: a captured pair, core_top_ds CAP_FIRST; 2: a post too, dropped; 3: one post between two of the ring's blocks; 4: ... while the FIFO holds under 128 words, core_top_ds CAP_FIRST 3) goes into the write FIFO before the ring's next block, not only when the ring asks for nothing
//   RA: nds_g3d_ring RA. HOTR: the hurried ring read goes before the urgent write chain (nds_sdram_bus m_hotw bit 6)
// Clocks: clk_mem 10 ns, clk_sys 15, clk_bus 30 from aligned edges
`timescale 1ns/1ps
module tb_ring_wait #(parameter integer W0 = 0, WX = 0, RA = 0, HOTR = 0, CAPF = 0, WF_HOT = 192);
  localparam integer XA = 8, XW = 58, NP = 7;
  logic clk_sys = 0, clk_mem = 0, clk_bus = 0;
  always #7.5 clk_sys = !clk_sys; always #5 clk_mem = !clk_mem; always #15 clk_bus = !clk_bus;
  logic init = 1, rst = 1, run = 0;
  integer frames = 2, rast = 1538, vw = 0, cap = 0, capn = 4, post = 0, scat = 0, blk = 0, p0 = 0, card = 0, seed = 1;
  wire [NP-1:0] p_valid, p_we, p_take, p_w; wire [NP*24-1:0] p_addr; wire [NP*4-1:0] p_n, p_be; wire [NP*32-1:0] p_wdata; wire [31:0] p_wd;
  wire [NP-1:0] wb_v, ws_v; wire [31:0] wb_d, ws_d;
  integer sc = 0, vl = 210, frame = 0;
  always @(posedge clk_sys) if (run) begin if (sc == 4259) begin sc <= 0; vl <= vl == 262 ? 0 : vl + 1; end else sc <= sc + 1; end

  // ---- port 1: the card's words, one every +card clk_bus
  logic c_v = 0; integer cgap = 0; logic [23:0] c_a = 24'h300000; wire c_r;
  always @(posedge clk_bus) if (run && card != 0) begin cgap <= cgap + 1; if (c_r) begin c_v <= 0; c_a <= {c_a[23:12], c_a[11:0] + 12'd1}; end else if (!c_v && cgap >= card) begin c_v <= 1; cgap <= 0; end end
  nds_sdram_bport #(.SHARED(1), .SYNC_TAKE(1)) bp_bridge (.clk_bus, .clk_mem, .reset(rst), .c_valid(c_v), .c_write(1'b1), .c_quad(1'b0), .c_addr(c_a), .c_wdata(32'd0), .c_be(4'hF),
    .c_ready(c_r), .r_valid(), .r_data(), .m_valid(p_valid[1]), .m_nx(p_nx1), .m_we(p_we[1]), .m_addr(p_addr[47:24]), .m_n(p_n[7:4]), .m_wdata(p_wdata[63:32]), .m_be(p_be[7:4]), .m_take(p_take[1]),
    .w_valid(wb_v[1]), .w_data(wb_d));
  // ---- ports 0, 2, 6
  logic v_req = 0, b_req = 0; wire v_ack, v_rv, b_ack, b_rv; logic [23:0] v_a = 24'h390000, b_a = 0;
  wire rg_rreq, rg_rack, rg_rvalid, rg_hurry, rg_wreq; wire [23:0] rg_raddr, rg_waddr; wire [31:0] rg_wdata;
  nds_sdram_xport #(.QW(4), .SHARED(1), .RREG(0)) x_vrd (.clk_sys, .clk_mem, .s_half(1'b0), .s_hot(1'b0), .m_hot(), .reset(rst), .s_req(v_req), .s_we(1'b0), .s_quad(1'b1),
    .s_addr(v_a), .s_wdata(32'd0), .s_be(4'hF), .s_ack(v_ack), .s_rvalid(v_rv), .s_rdata(), .m_valid(p_valid[0]), .m_nx(p_nx0), .m_we(p_we[0]), .m_addr(p_addr[23:0]), .m_n(p_n[3:0]),
    .m_wdata(p_wdata[31:0]), .m_be(p_be[3:0]), .m_take(p_take[0]), .w_valid(ws_v[0]), .w_data(ws_d));
  nds_sdram_xport #(.QW(8), .SHARED(1), .RREG(0)) x_vram (.clk_sys, .clk_mem, .s_half(1'b0), .s_hot(1'b1), .m_hot(), .reset(rst), .s_req(b_req), .s_we(1'b0), .s_quad(1'b1),
    .s_addr(b_a), .s_wdata(32'd0), .s_be(4'hF), .s_ack(b_ack), .s_rvalid(b_rv), .s_rdata(), .m_valid(p_valid[2]), .m_we(p_we[2]), .m_addr(p_addr[71:48]), .m_n(p_n[11:8]),
    .m_wdata(p_wdata[95:64]), .m_be(p_be[11:8]), .m_take(p_take[2]), .w_valid(ws_v[2]), .w_data(ws_d));
  nds_sdram_xport #(.QW(8), .SHARED(1), .RREG(0)) x_rg (.clk_sys, .clk_mem, .s_half(1'b0), .s_hot(1'b0), .m_hot(), .reset(rst), .s_req(rg_rreq), .s_we(1'b0), .s_quad(1'b1),
    .s_addr(rg_raddr), .s_wdata(32'd0), .s_be(4'hF), .s_ack(rg_rack), .s_rvalid(rg_rvalid), .s_rdata(), .m_valid(p_valid[6]), .m_we(p_we[6]), .m_addr(p_addr[167:144]), .m_n(p_n[27:24]),
    .m_wdata(p_wdata[223:192]), .m_be(p_be[27:24]), .m_take(p_take[6]), .w_valid(ws_v[6]), .w_data(ws_d));
  assign p_valid[5:3] = 0, p_we[5:3] = 0, p_addr[143:72] = 0, p_n[23:12] = 0, p_wdata[191:96] = 0, p_be[23:12] = 0;

  // ---- the write FIFO and its glue
  wire bw_full, bw_empty, bw_read, bw_valid; wire [XW-1:0] bw_q; wire [XA:0] bw_fill_x, bw_pcnt_x; wire [8:0] bw_fill = 9'(bw_fill_x);
  logic vw_req = 0, vw_hot = 0, cp_v = 0, po_v = 0, vw_or_wf = 0, wf_hot = 0; logic [23:0] vw_addr = 24'h380000, cp_a = 0, po_a = 0; logic [3:0] rg_k = 0;
  // nds_vram's words: a captured pair is offered as soon as it is there, whatever its state machine does (cw_pair = cap_v); a post from S_POST, behind the pair
  wire cw_v = cp_v || po_v; wire [23:0] cw_addr = cp_v ? cp_a : po_a;
  always @(posedge clk_sys) begin wf_hot <= WF_HOT != 0 && !rst && (bw_fill >= 9'(WF_HOT) || (wf_hot && bw_fill > 9'(WF_HOT / 2))); vw_or_wf <= vw_hot || (WF_HOT != 0 && wf_hot); end
  wire rg_end = rg_go && rg_k == 4'd7;
  logic cw_1st = 0; always @(posedge clk_sys) cw_1st <= CAPF == 2 ? cw_v : (CAPF != 0 && cp_v) || (CAPF >= 3 && rg_end && cw_v && (CAPF == 3 || bw_fill < 9'd128));
  logic [1:0] vwh_s = 0, hzr_s = 0;
  always @(posedge clk_mem) begin vwh_s <= {vwh_s[0], vw_or_wf}; hzr_s <= {hzr_s[0], rg_hurry}; end
  wire rg_go = rg_wreq && !bw_full && (rg_k != 0 || (!vw_req && !vw_hot && !(WF_HOT != 0 && wf_hot) && !cw_1st));
`ifdef CAP_FIRST_MUT
  wire cw_ok = CAPF != 0 || !rg_wreq;     // (mutant: in the ring's clock too)
`else
  wire cw_ok = cw_1st || !rg_wreq;
`endif
  integer twice = 0; always @(posedge clk_sys) if (rg_go && cw_go) twice <= twice + 1;
  wire cw_go = cw_v && !bw_full && rg_k == 4'd0 && cw_ok && !vw_req, vw_ack = vw_req && !bw_full && !rg_go;
  always @(posedge clk_sys) if (rst) rg_k <= 0; else if (rg_go) rg_k <= rg_k == 4'd7 ? 4'd0 : rg_k + 1'b1;
  nds_dcfifo #(.W(XW), .A(XA)) x_vwr (.wclk(clk_sys), .wreset(rst), .wr(vw_ack || rg_go || cw_go), .wdata({2'b11, rg_go ? {rg_waddr, rg_wdata} : cw_go ? {cw_addr, 32'd0} : {vw_addr, 32'd0}}),
    .full(bw_full), .wempty(bw_empty), .wfill(bw_fill_x), .wpcnt(bw_pcnt_x), .overflow(), .rclk(clk_mem), .rd(bw_read), .valid(bw_valid), .rdata(bw_q));

  wire ready; wire [15:0] dq; wire [12:0] a; wire [1:0] ba, dqm; wire nwe, nras, ncas, cke, sclk;
  wire p_nx0, p_nx1;            // (W0, WX: core_top_ds TSP_2D bit 4 and SDB_WX, timing only)
  nds_sdram_bus #(.W0(W0), .WX(WX), .RT_LFSR(1), .BMAP(1), .AHEAD(1), .HOT(1), .N(NP), .OPEN(1), .OUT_REG(1), .OB_M10K(0), .HURRY(1), .WRAP(0), .WREG(0), .RV(6)) sdram (
    .m_hurry({hzr_s[1], 3'b000, 1'b1, 2'b00}), .m_cut(7'h7F), .m_first(7'h40), .m_hotw({HOTR != 0 && hzr_s[1], 6'b000010}), .clk(clk_mem), .init, .ready,
    .m_valid(p_valid), .m_nx0(p_nx0), .m_nx({5'd0, p_nx1, 1'b0}), .m_we(p_we), .m_addr(p_addr), .m_n(p_n), .m_wdata(p_wdata), .m_be(p_be), .m_take(p_take), .w_valid(p_w), .w_data(p_wd), .ref_late(), .bw_hot(vwh_s[1]),
    .bw_valid, .bw_addr(bw_q[55:32]), .bw_data(bw_q[31:0]), .bw_he(bw_q[57:56]), .bw_read,
    .SDRAM_DQ(dq), .SDRAM_A(a), .SDRAM_BA(ba), .SDRAM_DQML(dqm[0]), .SDRAM_DQMH(dqm[1]), .SDRAM_nWE(nwe), .SDRAM_nRAS(nras), .SDRAM_nCAS(ncas), .SDRAM_CKE(cke), .SDRAM_CLK(sclk));
  nds_sdram_words #(.N(NP), .SEL(7'b0001010), .A(3)) words_bus (.clk_mem, .w_valid(p_w), .w_data(p_wd), .rclk(clk_bus), .o_valid(wb_v), .o_data(wb_d));
  nds_sdram_words #(.N(NP), .SEL(7'b1010101), .A(4), .RS(1)) words_sys (.clk_mem, .w_valid(p_w), .w_data(p_wd), .rclk(clk_sys), .o_valid(ws_v), .o_data(ws_d));
  wire #2.0 chip_clk = sclk;
  sdram_chip_model #(.CAS(3), .T_AC(6.0), .T_OH(2.5), .T_RET(2.0)) chip (.clk(chip_clk), .cke, .ncs(1'b0), .nras, .ncas, .nwe, .a, .ba, .dqm, .dq);

  // ---- the ring, a raster (a line every +rast clocks at most, 6 clocks a pixel at least) and a display
  logic [8:0] lv_fin = 0;      // the lines finished, as nds_gpu3d counts them
  logic frame_go = 0, l3d_go = 0, px_valid = 0; logic [7:0] l3d_line = 0, l3d_raddr = 0, px_x = 0, px_y = 0; logic [22:0] px_color = 0; wire [22:0] l3d_rdata; wire [8:0] y_lim; wire l3d_have; wire [3:0] st_busy;
  function automatic logic [22:0] pix(input int f, input int y, input int x); logic [31:0] h = 32'(f) * 32'h9E3779B1 ^ 32'(y) * 32'h85EBCA6B ^ 32'(x) * 32'hC2B2AE35; return h[22:0] ^ h[31:9]; endfunction
  nds_g3d_ring #(.LEAD(192), .YLAG(2), .RPRI(1), .WYLD(1), .FENCE(1), .COPY_SHARE(1), .RH_AT(2800), .RA(RA != 0)) dut (.clk(clk_sys), .rst, .frame_go, .again(1'b0), .l3d_go, .l3d_line, .l3d_raddr, .l3d_rdata, .y_lim, .l3d_have, .st_busy,
    .r_go(9'd0), .fp_line(8'd0), .fp_act(1'b0), .ll_rd(), .ll_slot(), .ll_x(), .ll_ack(1'b0), .ll_q(23'd0), .px_valid, .px_x, .px_y, .px_color, .rg_wreq, .rg_waddr, .rg_wdata, .rg_wack(rg_go),
    .rg_rreq, .rg_hurry, .rg_raddr, .rg_rack, .rg_rvalid, .rg_rdata(ws_d), .rg_wfill(bw_fill), .rg_wpcnt(9'(bw_pcnt_x)), .lv_fin, .rg_wdrained(bw_empty));
  always @(posedge clk_sys) if (rst || frame_go) lv_fin <= 0; else if (px_valid && px_x == 8'hFF) lv_fin <= {1'b0, px_y} + 9'd1;
  integer ry = 192, rx = 0, rt = 0; logic rgap = 0;       // the raster's line and pixel
  always @(posedge clk_sys) begin
    px_valid <= 0; rt <= rt + 1;
    if (frame_go) begin ry <= 0; rx <= 0; rt <= 0; end
    else if (ry < 192 && rt >= (rx == 0 ? rast - 1536 : 6)) begin
      if (rx != 0 || (int'(y_lim) >= (ry + 2 > 191 ? 191 : ry + 2) && !st_busy[ry[1:0]])) begin
        px_valid <= 1; px_x <= 8'(rx); px_y <= 8'(ry); px_color <= pix(frame, ry, rx); rt <= 1;
        if (rx == 255) begin rx <= 0; ry <= ry + 1; end else rx <= rx + 1;
      end
    end
  end
  longint now = 0, t_in [3], msum = 0; integer mmin = 99999, mline = 0, late = 0, lines = 0, wrong = 0, hist [5], x; logic chk = 0; logic [7:0] cl;
  initial for (int i = 0; i < 5; i++) hist[i] = 0;
  always @(posedge clk_sys) begin
    now <= now + 1; frame_go <= 0; l3d_go <= 0;
    for (int s = 0; s < 2; s++) if (!dut.rb_v[s]) t_in[s] = now;
    if (run && sc == 40) begin
      if (vl == 215) begin frame_go <= 1; frame <= frame + 1; end
      if (vl < 192 && frame > 0) begin l3d_go <= 1; cl <= 8'(vl); end
    end
    if (l3d_go) l3d_line <= cl;
    if (run && sc == 42 && vl < 192 && frame > 0) begin
      chk <= l3d_have; lines <= lines + 1;
      if (!l3d_have) late <= late + 1;
      else if (vl > 0) begin                       // (line 0 is in long before)
        automatic integer m = int'(now - t_in[vl[0]]); msum <= msum + m; if (m < mmin) begin mmin <= m; mline <= vl; end hist[m / 1000 > 4 ? 4 : m / 1000]++;
      end
    end
    x = sc - 50; if (x == 258) chk <= 0; if (x >= 0 && x < 256) l3d_raddr <= 8'(x);
    if (chk && x >= 2 && x < 258 && l3d_rdata !== pix(frame, int'(cl), x - 2)) begin wrong <= wrong + 1; if (wrong < 4) $display("  line %0d x %0d: got %h want %h", cl, x - 2, l3d_rdata, pix(frame, int'(cl), x - 2)); end
  end

  // ---- the bottom screen: +vw lines of 128 words a display line; the capture: 128 words from clock 200, one every +capn clocks at best (8: the 2D engine at 4 clocks a pixel);
  //      posts of a CPU or DMA every +post clocks; 2D and 3D blocks +blk clocks after the last (1: back to back, four in flight); +p0 video quads
  integer vk = 0, vpend = 0, vgap = 0, vt = 0, vworst = 0, vlate = 0; logic von = 0;
  integer ck = 0, cg = 0, ct = 0, cworst = 0, clate = 0, capl = 0, pq = 0, pgap = 0, bgap = 0, bfl = 0, vst = 0, q0 = 0, w0 = 0, wt = 0, wtm = 0; logic f0 = 0; longint csum = 0, wsum = 0;
  logic [23:0] capa = 24'h200000, posta = 24'h100000;
  always @(posedge clk_sys) if (run) begin
    automatic integer pe = vpend; automatic logic on = von;
    if (vw != 0) begin
      if (sc == 526 && vl < 192) begin if (on) vw_hot <= 1; else vt <= 0; pe += vw; if (!on) begin on = 1; vk <= 0; pe--; end end else vt <= vt + 1;
      if (vw_ack) begin vw_req <= 0; vgap <= 0; vw_addr <= vw_addr == 24'h38BFFF ? 24'h380000 : vw_addr + 1'b1;
        if (vk == 127) begin vk <= 0; if (pe > 0) pe--; else begin on = 0; vw_hot <= 0; if (vt > vworst) vworst <= vt; if (vt > 4260) vlate <= vlate + 1; end end else vk <= vk + 1; end
      else if (on && !vw_req) begin if (vgap >= 1) vw_req <= 1; else vgap <= vgap + 1; end
      vpend <= pe; von <= on;
    end
  end
  always @(posedge clk_sys) if (run) begin
    automatic integer f = bfl;
    if (cap != 0 && vl < 192 && sc == 200) begin ck <= 128; ct <= 0; capl <= capl + 1; if (ck > 0) clate <= clate + 1; end else ct <= ct + 1;
    if (cg > 0) cg <= cg - 1;
    if (cp_v && !cw_go) begin wsum <= wsum + 1; wt <= wt + 1; if (wt + 1 > wtm) wtm <= wt + 1; end else wt <= 0;      // (the 2D engine stands still)
    if (!cp_v && ck > 0 && cg == 0) begin cp_v <= 1; cp_a <= capa; end
    if (post != 0) begin if (pgap >= post) begin if (pq < 17) begin pq <= pq + 1; pgap <= 0; end end else pgap <= pgap + 1; end
    if (b_rv) f--;
    if (b_ack) begin b_req <= 0; f += 8; bgap <= 0; end
    else if (blk != 0 && !b_req && !po_v) begin if (bgap >= blk && f <= 24) begin b_req <= 1; b_a <= 24'({$urandom} % 'h3000) * 24'd8; end else bgap <= bgap + 1; end
    bfl <= f;
    if (cw_go) begin
      if (cp_v) begin cp_v <= 0; if (!(cap != 0 && vl < 192 && sc == 200)) ck <= ck - 1; cg <= capn; capa <= capa + 1'b1; if (ck == 1) begin csum <= csum + ct; if (ct > cworst) cworst <= ct; end end
      else begin po_v <= 0; vst <= 0; pq <= pq - (pgap >= post && post != 0 && pq < 17 ? 0 : 1); posta <= {posta[23:17], 17'(posta + 24'(scat == 1 ? 257 : scat == 2 ? 2 : 1))}; end end
    else if (!po_v && !b_req) begin
      if (vst < 2) vst <= vst + 1;
      else if (pq > 0) begin po_v <= 1; po_a <= posta; end
    end
    if (sc == 0) q0 <= p0; if (v_ack) v_req <= 0; if (v_rv) begin if (w0 == 3) begin w0 <= 0; f0 <= 0; end else w0 <= w0 + 1; end
    if (!f0 && q0 > 0 && sc != 0) begin f0 <= 1; v_req <= 1; q0 <= q0 - 1; v_a <= v_a == 24'h39BFFC ? 24'h390000 : v_a + 24'd4; end
  end
  // what every port was given and when: a sum over the takes
  longint tsum = 0, tnow = 0; integer tn = 0;
  always @(posedge clk_mem) if (run) begin tnow <= tnow + 1; if (p_take != 0) begin tn <= tn + 1; tsum <= tsum * 31 + tnow * 8 + longint'(p_take); end end
  integer fillm = 0, tk2 = 0, hotn = 0, hr = 0, hrm = 0, memn = 0;
  always @(posedge clk_sys) if (run && int'(bw_fill) > fillm) fillm <= int'(bw_fill);
  always @(posedge clk_mem) if (run) begin memn <= memn + 1; if (p_take[2]) tk2 <= tk2 + 1; if (vwh_s[1]) begin hotn <= hotn + 1; hr <= hr + 1; if (hr + 1 > hrm) hrm <= hr + 1; end else hr <= 0; end

  initial begin
    void'($value$plusargs("frames=%d", frames)); void'($value$plusargs("rast=%d", rast)); void'($value$plusargs("vw=%d", vw)); void'($value$plusargs("cap=%d", cap)); void'($value$plusargs("capn=%d", capn));
    void'($value$plusargs("post=%d", post)); void'($value$plusargs("scat=%d", scat)); void'($value$plusargs("blk=%d", blk)); void'($value$plusargs("p0=%d", p0)); void'($value$plusargs("card=%d", card));
    void'($value$plusargs("seed=%d", seed)); void'($urandom(seed));
    #300; @(posedge clk_bus); init = 0; wait (ready); repeat (10) @(posedge clk_bus); rst = 0; repeat (100) @(posedge clk_sys); run = 1;
    wait (frame == frames + 1);
    $display("RA %0d HOTR %0d CAPF %0d | lines %0d late %0d wrong %0d lost %0d | margin least %0d (line %0d) mean %0d, lines <1000 %0d <2000 %0d <3000 %0d | capture mean %0d worst %0d late %0d, its words waited %0d a line, longest %0d | bottom worst %0d late %0d | fill %0d urgent %0d%% longest %0d clk | blocks a line %0d",
      RA, HOTR, CAPF, lines, late, wrong, twice, mmin, mline, lines > late ? msum / (lines - late) : 0, hist[0], hist[1], hist[2], capl > 0 ? csum / capl : 0, cworst, clate, capl > 0 ? wsum / capl : 0, wtm, vworst, vlate, fillm, 100 * longint'(hotn) / memn, hrm * 2 / 3, tk2 / (lines * 263 / 192));
    if (W0 != 0) $display("takes %0d, their ports and clocks %h", tn, tsum);
    if (chip.errors != 0) $display("CHIP ERRORS %0d", chip.errors);
    $finish;
  end
endmodule
