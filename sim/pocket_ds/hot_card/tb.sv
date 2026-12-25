// The Pocket's words against the urgent write chain (core_top_ds WF_HOT, HOT_CARD): the real nds_sdram_bus, nds_sdram_mc, ports,
// FIFOs, nds_bport_share, nds_fifo_drain and nds_save_read at the card's settings, the write chain's glue as in core_top_ds, the
// chip model. The DS's clients are made up here, each with a rate of its own (plusargs). Two jobs, one at a time as on the bridge:
//   +job=0  the Pocket writes a word every +ns: does the bridge's FIFO (64 words) fill?
//   +job=1  the Pocket reads the save, a word every +ns: is every word the save's own?
//   +job=2  the save's write as a whole: core_bridge_cmd_lean, nds_apf_host and a Pocket that takes a command up and reads the save (SW words, +ns)
//           into its file. The traffic runs for +lines, then +quiet us without it. Whenever the core counts the save as written the file must be
//           the save; at the end too. +gba=1: the GBA slot's save. SAVE_DRY 0: without the repair (core_top_ds SAVE_DRY)
// Clocks: clk_mem 10 ns, clk_sys 15, clk_bus 30 from aligned edges (the PLL's), clk_74a 13.54. (+ns counts in these units: 0.5 % long)
`timescale 1ns/1ps
module tb_hot_card #(parameter integer W0 = 0, WX = 0, HOT_CARD = 1, WF_HOT = 192, HOLD = 1, SAVE_DRY = 0, SAVE_LOW = 0, SV_SLOW = 4,
  CAPF = 0, RA = 0, HC_FILL = 0, HC_FIRST = 0);
  // CAPF (core_top_ds CAP_FIRST): a captured pair is offered at once and goes before the ring's next block. RA (G3D_RAHD): the ring's needed
  // line asks for its next block while the last one's words still come. HOLD (RG_HOLD): the ring waits while the write FIFO is urgent
  localparam integer VW_HOT = 1, XA = 8, XW = 58, NP = 7;
  logic clk_sys = 0, clk_mem = 0, clk_bus = 0, clk_74a = 0;
  always #7.5 clk_sys = !clk_sys; always #5 clk_mem = !clk_mem; always #15 clk_bus = !clk_bus; always #6.77 clk_74a = !clk_74a;
  logic init = 1, rst = 1, run = 0;
  integer job = 0, lines = 526, ring = 0, ringlines = 192, ringat = 0, vw = 0, cap = 0, capn = 4, post = 0, scat = 0, blk = 0, hur = 1, p0 = 0, p6 = 0, seed = 1;
  integer per = 1190;

  wire [NP-1:0] p_valid, p_we, p_take, p_w; wire [NP*24-1:0] p_addr; wire [NP*4-1:0] p_n, p_be; wire [NP*32-1:0] p_wdata; wire [31:0] p_wd;
  wire [NP-1:0] wb_v, ws_v; wire [31:0] wb_d, ws_d;
  // ---- line time
  integer sc = 0, ln = 0; longint t_s = 0;
  always @(posedge clk_sys) if (run) begin t_s <= t_s + 1; if (sc == 4259) begin sc <= 0; ln <= ln + 1; end else sc <= sc + 1; end
  wire l0 = run && sc == 0; wire [31:0] fl = ln % 263;

  // ---- port 1: the bridge's words
  logic f_wr = 0; logic [56:0] f_wdata = 0; wire f_full, f_ovf, f_valid, f_rd; wire [56:0] f_rdata; wire [6:0] f_fill;
  nds_dcfifo #(.W(57), .A(6)) wfifo (.wclk(clk_74a), .wreset(rst), .wr(f_wr), .wdata(f_wdata), .full(f_full), .overflow(f_ovf), .wempty(), .wfill(f_fill), .wpcnt(),
    .rclk(clk_bus), .rd(f_rd), .valid(f_valid), .rdata(f_rdata));
  wire d_valid, d_ready; wire [23:0] d_addr; wire [31:0] d_wdata;
  nds_fifo_drain drain (.clk(clk_bus), .f_valid, .f_data(f_rdata), .f_rd, .mk_valid(), .mk_err(), .m_valid(d_valid), .m_addr(d_addr), .m_wdata(d_wdata), .m_ready(d_ready));
  nds_sdram_bport #(.SHARED(1), .SYNC_TAKE(1)) bp_bridge (.clk_bus, .clk_mem, .reset(rst), .c_valid(d_valid), .c_write(1'b1), .c_quad(1'b0), .c_addr(d_addr),
    .c_wdata(d_wdata), .c_be(4'hF), .c_ready(d_ready), .r_valid(), .r_data(), .m_valid(p_valid[1]), .m_nx(p_nx[1]), .m_we(p_we[1]), .m_addr(p_addr[47:24]), .m_n(p_n[7:4]),
    .m_wdata(p_wdata[63:32]), .m_be(p_be[7:4]), .m_take(p_take[1]), .w_valid(wb_v[1]), .w_data(wb_d));

  // ---- port 3: the save's reads behind nds_bport_share, beside the ROM cache's: +serv: the service CPU's single reads, that many clk_bus
  // after the last one's word; +card: the DS card's quads (ROM hits), +card clk_bus apart. One at a time, as nds_cart_scpu asks
  integer serv = 0, card = 0, sg = 0, cg = 0, cdue = 0, cwait = 0, cwm = 0, creads = 0; logic ca_v = 0, ca_q = 0; logic [23:0] ca_a = 24'h300000; wire ca_r, ca_rv;
  always @(posedge clk_bus) if (run) begin
    sg <= sg + 1; cg <= cg + 1;
    if (ca_v || cdue > 0) begin cwait <= cwait + 1; if (cwait > cwm) cwm <= cwait; end else cwait <= 0;
    if (ca_r) begin ca_v <= 0; cdue <= ca_q ? 4 : 1; creads <= creads + 1; end
    if (ca_rv) begin if (cdue == 1 && !ca_q) sg <= 0; cdue <= cdue - 1; end
    if (!ca_v && !ca_r && cdue == 0) begin
      if (card != 0 && cg >= card) begin ca_v <= 1; ca_q <= 1; ca_a <= 24'h300000 + 24'(({$urandom} % 'h4000) * 4); cg <= 0; end
      else if (serv != 0 && sg >= serv) begin ca_v <= 1; ca_q <= 0; ca_a <= 24'h2F0000 + 24'({$urandom} % 'h1000); end
    end
  end
  logic j2_rd = 0; logic [31:0] j2_a = 0;
  logic fl_go = 0, bridge_rd = 0; logic [31:0] bridge_addr = 0; wire sv_ready; wire [31:0] save_rd; wire [18:0] SW = job == 2 ? 19'h1000 : 19'h8000;   // (job 2: 16 KiB, short enough for many writes)
  integer gba = 0; wire h_start, h_g; wire sv_dry, sv_low;
  wire m_v, m_r, m_rv; wire [23:0] m_a; wire [31:0] r_data4;
  nds_save_read #(.THREE(1), .WORDS3(19'h1000), .DRY(SAVE_DRY != 0), .LOW(SAVE_LOW)) save_read (.low(sv_low), .dry(sv_dry), .clk(clk_74a), .reset(rst), .rq(1'b0), .rq_id(16'd0), .rq_ack(), .fl3(1'b0), .flg(h_g), .fnm(1'b0), .fl(fl_go || h_start), .ready(sv_ready), .words(SW),
    .bridge_rd(job == 2 ? j2_rd : bridge_rd), .bridge_addr(job == 2 ? j2_a : bridge_addr), .selected(), .bridge_data(save_rd), .clk_bus, .reset_bus(rst), .m_valid(m_v), .m_addr(m_a), .m_ready(m_r), .m_rvalid(m_rv), .m_rdata(r_data4));
  wire sh_valid, sh_write, sh_quad, sh_ready, sh_rvalid; wire [23:0] sh_addr; wire [31:0] sh_wdata; wire [3:0] sh_be; wire sh_own;
  nds_bport_share #(.BLOW(SAVE_LOW != 0)) x_share (.b_low(sv_low), .clk(clk_bus), .reset(rst), .a_valid(ca_v), .a_write(1'b0), .a_quad(ca_q), .a_addr(ca_a), .a_wdata(32'd0), .a_be(4'd0), .a_ready(ca_r), .a_rvalid(ca_rv),
    .b_valid(m_v), .b_addr(m_a), .b_ready(m_r), .b_rvalid(m_rv), .c_valid(sh_valid), .c_write(sh_write), .c_quad(sh_quad), .c_addr(sh_addr), .c_wdata(sh_wdata), .c_be(sh_be),
    .c_ready(sh_ready), .r_valid(sh_rvalid), .b_own(sh_own));
  nds_sdram_bport #(.SHARED(1)) bp_cache (.clk_bus, .clk_mem, .reset(rst), .c_valid(sh_valid), .c_write(sh_write), .c_quad(sh_quad), .c_addr(sh_addr), .c_wdata(sh_wdata),
    .c_be(sh_be), .c_ready(sh_ready), .r_valid(sh_rvalid), .r_data(r_data4), .m_valid(p_valid[3]), .m_nx(p_nx[3]), .m_we(p_we[3]), .m_addr(p_addr[95:72]), .m_n(p_n[15:12]),
    .m_wdata(p_wdata[127:96]), .m_be(p_be[15:12]), .m_take(p_take[3]), .w_valid(wb_v[3]), .w_data(wb_d));

  // ---- ports 0, 2, 6 (clk_sys)
  logic v_req = 0, r_req = 0; wire v_ack, v_rv, r_ack, r_rv; logic [23:0] v_a = 24'h390000, r_a = 24'h080400;
  logic b_req = 0; wire b_ack, b_rv; logic [23:0] b_a = 0;
  nds_sdram_xport #(.QW(4), .SHARED(1), .RREG(0)) x_vrd (.clk_sys, .clk_mem, .s_half(1'b0), .s_hot(1'b0), .m_hot(), .reset(rst), .s_req(v_req), .s_we(1'b0), .s_quad(1'b1),
    .s_addr(v_a), .s_wdata(32'd0), .s_be(4'hF), .s_ack(v_ack), .s_rvalid(v_rv), .s_rdata(), .m_valid(p_valid[0]), .m_nx(p_nx[0]), .m_we(p_we[0]), .m_addr(p_addr[23:0]), .m_n(p_n[3:0]),
    .m_wdata(p_wdata[31:0]), .m_be(p_be[3:0]), .m_take(p_take[0]), .w_valid(ws_v[0]), .w_data(ws_d));
  nds_sdram_xport #(.QW(8), .SHARED(1), .RREG(0)) x_vram (.clk_sys, .clk_mem, .s_half(1'b0), .s_hot(hur != 0), .m_hot(), .reset(rst), .s_req(b_req), .s_we(1'b0), .s_quad(1'b1),
    .s_addr(b_a), .s_wdata(32'd0), .s_be(4'hF), .s_ack(b_ack), .s_rvalid(b_rv), .s_rdata(), .m_valid(p_valid[2]), .m_we(p_we[2]), .m_addr(p_addr[71:48]), .m_n(p_n[11:8]),
    .m_wdata(p_wdata[95:64]), .m_be(p_be[11:8]), .m_take(p_take[2]), .w_valid(ws_v[2]), .w_data(ws_d));
  nds_sdram_xport #(.QW(8), .SHARED(1), .RREG(0)) x_rg (.clk_sys, .clk_mem, .s_half(1'b0), .s_hot(1'b0), .m_hot(), .reset(rst), .s_req(r_req), .s_we(1'b0), .s_quad(1'b1),
    .s_addr(r_a), .s_wdata(32'd0), .s_be(4'hF), .s_ack(r_ack), .s_rvalid(r_rv), .s_rdata(), .m_valid(p_valid[6]), .m_we(p_we[6]), .m_addr(p_addr[167:144]), .m_n(p_n[27:24]),
    .m_wdata(p_wdata[223:192]), .m_be(p_be[27:24]), .m_take(p_take[6]), .w_valid(ws_v[6]), .w_data(ws_d));
  assign p_valid[4] = 0, p_valid[5] = 0, p_we[4] = 0, p_we[5] = 0, p_addr[143:96] = 0, p_n[23:16] = 0, p_wdata[191:128] = 0, p_be[23:16] = 0;

  // ---- the write chain's FIFO and its glue, as core_top_ds has them
  wire bw_full, bw_read, bw_valid; wire [XW-1:0] bw_q; wire [XA:0] bw_fill_x; wire [8:0] bw_fill = 9'(bw_fill_x);
  logic vw_req = 0, vw_hot = 0, cw_v = 0, rg_wreq = 0; logic [23:0] vw_addr = 24'h380000, rg_waddr = 24'h080000, cw_addr = 0; wire rg_wlast = rg_waddr[7:0] == 8'hFF;
  logic load = 0; logic [23:0] load_a = 0; function automatic logic [31:0] pat(input logic [23:0] w); return 32'h1357_0000 ^ (w * 32'h0001_0203); endfunction
  logic vw_or_wf = 0, wf_hot = 0;
  always @(posedge clk_sys) begin
    wf_hot   <= WF_HOT != 0 && !rst && (bw_fill >= 9'(WF_HOT) || (wf_hot && bw_fill > 9'(WF_HOT / 2)));
    vw_or_wf <= WF_HOT != 0 && (vw_hot || wf_hot);
  end
  logic [1:0] vwh_s = 0, hz2_s = 0, hzr_s = 0; logic rg_hurry = 0; logic sh_own_m = 0;
  always @(posedge clk_mem) begin
    vwh_s <= {vwh_s[0], VW_HOT != 0 && (WF_HOT != 0 ? vw_or_wf : vw_hot)}; hz2_s <= {hz2_s[0], hur != 0}; hzr_s <= {hzr_s[0], rg_hurry}; 
`ifdef HOTC_OWN_MUT
    sh_own_m <= sh_own;                      // (mutant: only while the save owns the port)
`else
    sh_own_m <= sh_own | m_v;
`endif
  end
  logic [3:0] rg_k = 0;
  wire rg_hold = HOLD != 0 && WF_HOT != 0 && wf_hot;
  logic cp_v = 0, cw_1st = 0; logic [23:0] cp_a = 0; always @(posedge clk_sys) cw_1st <= CAPF != 0 && cp_v;
  wire rg_go = rg_wreq && !bw_full && (rg_k != 0 || (!vw_req && !(VW_HOT != 0 && vw_hot) && !rg_hold && !cw_1st));
  wire cw_go = (cw_v || cp_v) && !bw_full && rg_k == 4'd0 && (cw_1st || !rg_wreq) && !vw_req;
  always @(posedge clk_sys) if (rst) rg_k <= 0; else if (rg_go) rg_k <= rg_k == 4'd7 || rg_wlast ? 4'd0 : rg_k + 1'b1;
  wire vw_ack = vw_req && !bw_full && !rg_go;
  wire ld_go = load && !bw_full;
  nds_dcfifo #(.W(XW), .A(XA)) x_vwr (.wclk(clk_sys), .wreset(rst), .wr(vw_ack || rg_go || cw_go || ld_go),
    .wdata({2'b11, ld_go ? {load_a, pat(load_a)} : rg_go ? {rg_waddr, 32'd0} : cw_go ? {cp_v ? cp_a : cw_addr, 32'd0} : {vw_addr, 32'd0}}),
    .full(bw_full), .wempty(), .wfill(bw_fill_x), .wpcnt(), .overflow(), .rclk(clk_mem), .rd(bw_read), .valid(bw_valid), .rdata(bw_q));

  wire ready; wire [15:0] dq; wire [12:0] a; wire [1:0] ba, dqm; wire nwe, nras, ncas, cke, sclk;
  // HC_FILL (core_top_ds): a card word goes before the urgent chain only once so many wait
  logic f_deep = 0; wire f_deep_m;
`ifdef HC_FILL_MUT
  always @(posedge clk_74a) f_deep <= 1'b0;
`else
  always @(posedge clk_74a) f_deep <= HC_FILL != 0 && f_fill >= 7'(HC_FILL);
`endif
  nds_sync #(.W(1)) s_deep (.clk(clk_mem), .d(f_deep), .q(f_deep_m));
  logic hc_go = 0; always @(posedge clk_mem) hc_go <= HC_FIRST != 0 && HOT_CARD != 0 && vwh_s[1] && (HC_FILL == 0 || f_deep_m);     // HC_FIRST
  wire [NP-1:0] p_hotw = HOT_CARD != 0 ? NP'({sh_own_m, 1'b0, HC_FILL == 0 || f_deep_m, 1'b0}) : {NP{1'b0}};
  wire [NP-1:0] p_nx; assign p_nx[2] = 0, p_nx[6:4] = 0;     // (W0, WX: core_top_ds TSP_2D bit 4 and SDB_WX, timing only)
  nds_sdram_bus #(.W0(W0), .WX(WX), .RT_LFSR(1), .BMAP(1), .AHEAD(1), .HOT(1), .N(NP), .OPEN(1), .OUT_REG(1), .OB_M10K(0), .HURRY(1), .WRAP(0), .WREG(0), .RV(6)) sdram (
    .m_hurry({hzr_s[1], 3'b000, hz2_s[1], hc_go, 1'b0}), .m_cut(HC_FIRST != 0 ? 7'h7D : 7'h7F), .m_first(HC_FIRST != 0 ? 7'h42 : 7'h40), .m_hotw(p_hotw), .clk(clk_mem), .init, .ready,
    .m_valid(p_valid), .m_nx0(p_nx[0]), .m_nx(p_nx), .m_we(p_we), .m_addr(p_addr), .m_n(p_n), .m_wdata(p_wdata), .m_be(p_be), .m_take(p_take), .w_valid(p_w), .w_data(p_wd), .ref_late(), .bw_hot(vwh_s[1]),
    .bw_valid, .bw_addr(bw_q[55:32]), .bw_data(bw_q[31:0]), .bw_he(bw_q[57:56]), .bw_read,
    .SDRAM_DQ(dq), .SDRAM_A(a), .SDRAM_BA(ba), .SDRAM_DQML(dqm[0]), .SDRAM_DQMH(dqm[1]), .SDRAM_nWE(nwe), .SDRAM_nRAS(nras), .SDRAM_nCAS(ncas), .SDRAM_CKE(cke), .SDRAM_CLK(sclk));
  nds_sdram_words #(.N(NP), .SEL(7'b0001010), .A(3)) words_bus (.clk_mem, .w_valid(p_w), .w_data(p_wd), .rclk(clk_bus), .o_valid(wb_v), .o_data(wb_d));
  nds_sdram_words #(.N(NP), .SEL(7'b1010101), .A(4), .RS(1)) words_sys (.clk_mem, .w_valid(p_w), .w_data(p_wd), .rclk(clk_sys), .o_valid(ws_v), .o_data(ws_d));
  wire #2.0 chip_clk = sclk;
  sdram_chip_model #(.CAS(3), .T_AC(6.0), .T_OH(2.5), .T_RET(2.0)) chip (.clk(chip_clk), .cke, .ncs(1'b0), .nras, .ncas, .nwe, .a, .ba, .dqm, .dq);

  // ---- the DS's clients
  // the ring's writer: a finished line every +ring clocks from line +ringat of a frame, up to 4 wait
  integer staged = 0, prod = 0, left = 0, rgdone = 0;
  always @(posedge clk_sys) if (run && ring != 0) begin
    automatic integer st = staged;
    if (l0 && fl == ringat) left <= ringlines;
    if (left > 0 && st < 4) begin if (prod >= ring) begin prod <= 0; st++; left <= left - 1; end else prod <= prod + 1; end
    if (rg_go) begin rg_waddr <= rg_waddr == 24'h08BFFF ? 24'h080000 : rg_waddr + 1'b1; if (rg_wlast) begin st--; rgdone <= rgdone + 1; end end
    rg_wreq <= rg_go && rg_wlast ? st > 0 : rg_wreq || st > 0;
    staged <= st;
  end
  // the bottom screen: +vw lines of 128 words a display line from clock 526, a word at least 3 clocks after the last
  integer vk = 0, vpend = 0, vgap = 0, vlate = 0, vt = 0, vworst = 0; logic von = 0;
  always @(posedge clk_sys) if (run && vw != 0 && fl < 192 || von) begin
    automatic integer pe = vpend; automatic logic on = von;
    if (sc == 526 && fl < 192 && run) begin if (on) vw_hot <= 1; else vt <= 0; pe += vw; if (!on) begin on = 1; vk <= 0; pe--; end end else vt <= vt + 1;
    if (vw_ack) begin vw_req <= 0; vgap <= 0; vw_addr <= vw_addr == 24'h38BFFF ? 24'h380000 : vw_addr + 1'b1;
      if (vk == 127) begin vk <= 0; if (pe > 0) pe--; else begin on = 0; vw_hot <= 0; if (vt > vworst) vworst <= vt; if (vt > 4260) vlate <= vlate + 1; end end else vk <= vk + 1; end
    else if (on && !vw_req) begin if (vgap >= 1) vw_req <= 1; else vgap <= vgap + 1; end
    vpend <= pe; von <= on;
  end
  // the capture: 128 words a line, one every +capn clocks from clock 200; and the CPU's or a DMA's posts (they share nds_vram's S_POST)
  integer clate = 0, cleft = 0, capn_l = 0, ck = 0, cgap = 0, ct = 0, cworst = 0, pq = 0, pgap = 0; logic isc = 0; logic [23:0] capa = 24'h200000, posta = 24'h100000;
  // 2D/3D blocks: +blk clocks after the last (1: back to back, four in flight); a post only goes while none waits
  integer bgap = 0, bfl = 0, vst = 0;
  always @(posedge clk_sys) if (run) begin
    automatic integer f = bfl;
    if (cap != 0 && fl < 192) begin if (sc == 200) begin ck <= 128; ct <= 0; capn_l <= capn_l + 1; if (ck > 0) begin clate <= clate + 1; cleft <= cleft + ck; end end else ct <= ct + 1; end
    if (cgap > 0) cgap <= cgap - 1;
    if (post != 0) begin if (pgap >= post) begin if (pq < 17) begin pq <= pq + 1; pgap <= 0; end end else pgap <= pgap + 1; end
    if (b_rv) f--;
    if (b_ack) begin b_req <= 0; f += 8; bgap <= 0; end
    else if (blk != 0 && !b_req && !cw_v) begin if (bgap >= blk && f <= 24) begin b_req <= 1; b_a <= 24'({$urandom} % 'h3000) * 24'd8; end else bgap <= bgap + 1; end
    bfl <= f;
    if (CAPF != 0 && !cp_v && ck > 0 && cgap == 0) begin cp_v <= 1; cp_a <= capa; end
    if (cw_go && cp_v) begin cp_v <= 0; if (!(cap != 0 && fl < 192 && sc == 200)) ck <= ck - 1; cgap <= capn; capa <= capa + 1'b1; if (ck == 1 && ct > cworst) cworst <= ct; end
    else if (cw_go) begin cw_v <= 0; vst <= 0; if (isc) begin if (!(cap != 0 && fl < 192 && sc == 200)) ck <= ck - 1; cgap <= capn; capa <= capa + 1'b1; if (ck == 1 && ct > cworst) cworst <= ct; end
        else begin pq <= pq - (pgap >= post && post != 0 && pq < 17 ? 0 : 1); posta <= {posta[23:17], 17'(posta + 24'(scat == 1 ? 257 : scat == 2 ? 2 : 1))}; end end
    else if (!cw_v && !b_req) begin
      if (vst < 2) vst <= vst + 1;
      else if (CAPF == 0 && ck > 0 && cgap == 0) begin cw_v <= 1; isc <= 1; cw_addr <= capa; end
      else if (pq > 0) begin cw_v <= 1; isc <= 0; cw_addr <= posta; end
    end
  end
  // the video port: +p0 quads a line, one after the other; the ring's needed line: +p6 blocks from clock 2800, hurried
  integer q0 = 0, w0 = 0, q6 = 0, w6 = 0, o6 = 0; logic f0 = 0, f6 = 0;
  always @(posedge clk_sys) if (run) begin
    if (l0) q0 <= p0; if (v_ack) begin v_req <= 0; end if (v_rv) begin if (w0 == 3) begin w0 <= 0; f0 <= 0; end else w0 <= w0 + 1; end
    if (!f0 && q0 > 0 && !l0) begin f0 <= 1; v_req <= 1; q0 <= q0 - 1; v_a <= v_a == 24'h39BFFC ? 24'h390000 : v_a + 24'd4; end
    if (sc == 2800) q6 <= p6; if (r_ack) r_req <= 0; if (r_rv) begin if (w6 == 7) begin w6 <= 0; f6 <= 0; end else w6 <= w6 + 1; end
    o6 <= o6 + (r_ack ? 8 : 0) - (r_rv ? 1 : 0);
    if (RA != 0) begin if (!r_req && !r_ack && o6 <= 8 && q6 > 0 && sc != 2800) begin r_req <= 1; q6 <= q6 - 1; r_a <= r_a == 24'h08BFF8 ? 24'h080000 : r_a + 24'd8; end end
    else if (!f6 && q6 > 0 && sc != 2800) begin f6 <= 1; r_req <= 1; q6 <= q6 - 1; r_a <= r_a == 24'h08BFF8 ? 24'h080000 : r_a + 24'd8; end
    rg_hurry <= q6 > 0 || f6 || o6 > 0 || r_req;
  end

  // ---- the Pocket
  integer words = 0, lost = 0, fmax = 0, bad = 0, dry = 0, ahead, least = 999, took = 0; realtime nextw = 0;
  always @(posedge clk_74a) if (run && job == 0) begin
    f_wr <= 0;
    if ($realtime >= nextw) begin nextw = nextw + per; f_wr <= 1; f_wdata <= {1'b0, 24'h300000 + 24'(words & 'hFFFF), 32'(words)}; words <= words + 1; end
    if (f_wr && f_full) lost <= lost + 1;
    if (int'(f_fill) > fmax) fmax <= int'(f_fill);
  end
  logic [20:0] wp_s = 0; integer k = 0, ph = 0, rounds = 0; always @(posedge clk_74a) wp_s <= save_read.wp;
  always @(posedge clk_74a) if (run && job == 1) begin
    fl_go <= 0; bridge_rd <= 0;
    case (ph)
      0: begin fl_go <= 1; k <= 0; ph <= 1; end
      1: ph <= 2;
      2: ph <= 3;
      3: if (sv_ready && !fl_go) begin ph <= 4; nextw = $realtime; end
      4: if ($realtime >= nextw) begin nextw = nextw + per; bridge_rd <= 1; bridge_addr <= {8'h60, 24'(k * 4)}; ph <= 5; ahead = int'(wp_s) - k; if (k > 0 && k < int'(SW) - 300) begin if (ahead < least) least <= ahead; if (ahead <= 0) dry <= dry + 1; end end
      5: ph <= 6; 6: ph <= 7; 7: ph <= 8;
      8: begin words <= words + 1; if (save_rd !== pat(24'h040000 + 24'(k))) begin bad <= bad + 1; if (bad < 2) $display("  save word %0d: got %h want %h at line %0d", k, save_rd, pat(24'h040000 + 24'(k)), ln); end
           if (k == int'(SW) - 1) begin rounds <= rounds + 1; ph <= 0; end else begin k <= k + 1; ph <= 4; end end
      default: ;
    endcase
  end
  // ---- job 2: the host, the bridge's commands and the Pocket
  wire [31:0] cmd_rd, h_off, h_br, h_len, h_dtd, h_dtq; wire allc, h_rd, h_wr, h_get, h_open, h_ack, h_done, h_sv, h_abort, h_dtw, h_dth, h_sel; wire [3:0] h_live; wire [2:0] h_err; wire [9:0] h_dta;
  logic j2_wr = 0, h_dirty = 0; logic [31:0] j2_d = 0;
  core_bridge_cmd_lean #(.DT_SDP(1)) commands (.clk(clk_74a), .reset_n(), .bridge_endian_little(1'b0), .bridge_addr(j2_a), .bridge_rd(j2_rd),
    .bridge_rd_data(cmd_rd), .bridge_wr(j2_wr), .bridge_wr_data(j2_d), .status_boot_done(1'b1), .status_setup_done(1'b1), .status_running(1'b1),
    .dataslot_requestread_ack(1'b1), .dataslot_requestread_ok(1'b1), .dataslot_requestwrite_ack(1'b1), .dataslot_requestwrite_ok(1'b1), .dataslot_allcomplete(allc),
    .savestate_supported(1'b0), .savestate_addr(0), .savestate_size(0), .savestate_maxloadsize(0), .savestate_start_ack(1'b0), .savestate_start_busy(1'b0), .savestate_start_ok(1'b0),
    .savestate_start_err(1'b0), .savestate_load_ack(1'b0), .savestate_load_busy(1'b0), .savestate_load_ok(1'b0), .savestate_load_err(1'b0),
    .target_dataslot_read(h_rd), .target_dataslot_write(h_wr), .target_dataslot_getfile(h_get), .target_dataslot_openfile(h_open),
    .target_dataslot_ack(h_ack), .target_dataslot_done(h_done), .target_dataslot_err(h_err), .target_abort(h_abort), .target_live(h_live), .target_dataslot_id(h_g ? 16'd14 : 16'd10),
    .target_dataslot_slotoffset(h_off), .target_dataslot_bridgeaddr(h_br), .target_dataslot_length(h_len), .target_buffer_param_struct(32'h6000_0000), .target_buffer_resp_struct(h_br),
    .datatable_addr(h_dta), .datatable_wren(h_dtw), .datatable_data(h_dtd), .datatable_q(h_dtq), .datatable_hold(h_dth));
  // (MS_CLOCKS 74: a turn is 1 ms, a thousandth of the core's)
  nds_apf_host #(.FC_RAM(1), .LOG_POS(4), .PASS_A(0), .SAVE_FLUSH(1), .SAVE_POS(6), .SAVE_BASE_W(24'h04_0000), .GBA_ID(13), .LINK_FIX(127), .SV_SLOW(SV_SLOW), .SV_DRY(SAVE_DRY), .MS_CLOCKS(74)) host (
    .clk(clk_74a), .reset(rst), .allcomplete(allc), .sv_dirty(h_dirty), .sv_hold(1'b0), .sv_ready(sv_ready), .sv_dry(sv_dry), .sv_start(h_start), .tgt_write(h_wr), .tgt_sv(h_sv),
    .bridge_wr(j2_wr), .bridge_addr(j2_a), .bridge_wr_data(j2_d), .save_type(gba != 0 ? 3'd0 : 3'd2), .dt_addr(h_dta), .dt_wren(h_dtw), .dt_data(h_dtd), .dt_q(h_dtq), .dt_hold(h_dth),
    .tgt_read(h_rd), .tgt_offset(h_off), .tgt_bridge(h_br), .tgt_length(h_len), .tgt_ack(h_ack), .tgt_done(h_done), .tgt_err(h_err), .tgt_get(h_get), .tgt_open(h_open), .sv_g(h_g),
    .gba_dirty(gba != 0), .fc_recv(1'b0), .fc_data(120'd0), .fc_hold(1'b0), .bridge_rd(j2_rd), .tgt_live(h_live), .tgt_abort(h_abort), .f_full(1'b0), .fc_slot(14'd0));
  logic [31:0] file [0:32767]; integer writes = 0, badw = 0, counted = 0, cwrong = 0, over = 0, slowg = 0; logic [31:0] j2_v; realtime lastw = 0;
  function automatic integer filebad(); filebad = 0; for (int i = 0; i < int'(SW); i++) if (file[i] !== pat((gba != 0 ? 24'h030000 : 24'h040000) + 24'(i))) filebad++; endfunction
  task automatic wreg(input [31:0] ad, input [31:0] d); @(negedge clk_74a); j2_a = ad; j2_d = d; j2_wr = 1; @(negedge clk_74a); j2_wr = 0; repeat (15) @(negedge clk_74a); endtask
  task automatic rreg(input [31:0] ad); @(negedge clk_74a); j2_a = ad; j2_rd = 1; repeat (4) @(negedge clk_74a); j2_rd = 0; repeat (12) @(negedge clk_74a); j2_v = cmd_rd; endtask
  initial begin : pocket2
    #1; wait (job == 2 && run);
    if (gba != 0) force host.sv_wok = 1'b1;
    wreg(32'hF800_2000, 32'd1); wreg(32'hF800_2004, 32'h0010_0000); wreg(32'hF800_2030, 32'd10); wreg(32'hF800_2034, 32'd8192);
    wreg(32'hF800_0020, 32'd0); wreg(32'hF800_0000, 32'h434D_008F);
    for (int i = 0; i < 32768; i++) file[i] = 32'hDEAD_0000;
    wait (ln >= 8); @(negedge clk_74a); h_dirty = 1; @(negedge clk_74a); h_dirty = 0;
    forever begin
      rreg(32'hF800_1000);
      if (j2_v[31:16] == 16'h636D && j2_v[15:0] == 16'h0184) begin
        wreg(32'hF800_1000, 32'h6275_0000); writes++;
        if (writes > 5 && $realtime - lastw < 1.0e6 * (2 ** SV_SLOW) / 2) over++;             // (more writes than the slow turns allow)
        lastw = $realtime; nextw = $realtime;
        for (int i = 0; i < int'(SW); i++) begin
          for (int z = 0; z < (i % 256 == 255 ? 2 : 1); z++) begin                              // (a piece's end: the next word too, and again)
            while ($realtime < nextw) @(negedge clk_74a); nextw = nextw + per;
            @(negedge clk_74a); j2_a = 32'h6000_0000 + 4 * (i + z); j2_rd = 1; repeat (3) @(negedge clk_74a); j2_rd = 0; @(negedge clk_74a); if (z == 0) file[i] = save_rd;
          end
        end
        if (filebad() != 0) badw++;
        wreg(32'hF800_1000, 32'h6F6B_0000);
      end else if (j2_v == 32'h636D_0140) wreg(32'hF800_1000, 32'h6F6B_0000);
      else repeat (60) @(negedge clk_74a);
    end
  end
  integer qt = 0; logic qd = 0;       // the core counts the save as written: the file is the save
  always @(posedge clk_74a) if (job == 2) begin
    if (writes == 0 || h_dirty || h_sv || host.tst != 0 || host.sv_try != 0 || (gba != 0 ? host.sv_pg : host.sv_pend)) begin qt <= 0; qd <= 0; end
    else if (!qd) begin qt <= qt + 1; if (qt == 300) begin qd <= 1; counted <= counted + 1; if (filebad() != 0) cwrong <= cwrong + 1; end end
  end
  integer quiet = 0;
  // ---- the bus: longest time between takes while the port waits, longest urgent run
  longint w1 = 0, w1m = 0, hr = 0, hrm = 0, hotn = 0, memn = 0; wire pw = job == 0 ? p_valid[1] : p_valid[3] ;
  always @(posedge clk_mem) if (run) begin
    memn <= memn + 1; if (pw && !(job == 0 ? p_take[1] : p_take[3])) begin w1 <= w1 + 1; if (w1 + 1 > w1m) w1m <= w1 + 1; end else w1 <= 0;
    if (vwh_s[1]) begin hotn <= hotn + 1; hr <= hr + 1; if (hr + 1 > hrm) hrm <= hr + 1; end else hr <= 0;
  end
  integer tk [NP]; initial for (int i = 0; i < NP; i++) tk[i] = 0; always @(posedge clk_mem) if (run) for (int i = 0; i < NP; i++) if (p_take[i]) tk[i] = tk[i] + 1;
  // what every port was given and when: a sum over the takes
  longint tsum = 0, tnow = 0; integer tn = 0;
  always @(posedge clk_mem) if (run) begin tnow <= tnow + 1; if (p_take != 0) begin tn <= tn + 1; tsum <= tsum * 31 + tnow * 8 + longint'(p_take); end end
  integer fillm = 0; always @(posedge clk_sys) if (run && int'(bw_fill) > fillm) fillm <= int'(bw_fill);

  initial begin
    void'($value$plusargs("job=%d", job)); void'($value$plusargs("ns=%d", per)); void'($value$plusargs("lines=%d", lines)); void'($value$plusargs("ring=%d", ring));
    void'($value$plusargs("ringat=%d", ringat)); void'($value$plusargs("ringlines=%d", ringlines)); void'($value$plusargs("vw=%d", vw)); void'($value$plusargs("cap=%d", cap)); void'($value$plusargs("capn=%d", capn));
    void'($value$plusargs("post=%d", post)); void'($value$plusargs("scat=%d", scat)); void'($value$plusargs("blk=%d", blk)); void'($value$plusargs("hur=%d", hur)); void'($value$plusargs("p0=%d", p0)); void'($value$plusargs("p6=%d", p6));
    void'($value$plusargs("gba=%d", gba)); void'($value$plusargs("quiet=%d", quiet)); void'($value$plusargs("serv=%d", serv)); void'($value$plusargs("card=%d", card)); void'($value$plusargs("seed=%d", seed)); void'($urandom(seed));
    #300; @(posedge clk_bus); init = 0; wait (ready); repeat (10) @(posedge clk_bus); rst = 0; repeat (10) @(posedge clk_bus);
    if (job != 0) begin
      @(negedge clk_sys); load_a = job == 2 && gba != 0 ? 24'h030000 : 24'h040000; load = 1;
      while (load_a[15:0] < 16'(SW)) begin @(posedge clk_sys); if (ld_go) begin @(negedge clk_sys); load_a++; end end
      load = 0; repeat (600) @(posedge clk_sys);
    end
    repeat (6000) @(posedge clk_bus);        // (nds_save_read fills its 240 words after a reset, before any run)
    repeat (6000) @(posedge clk_bus);        // (nds_save_read fills its 240 words after a reset, before any run)
    nextw = $realtime; run = 1;
    wait (ln >= lines);
    if (job == 2) begin
      // (the clients finish what they have asked for: a request left standing at port 3 would keep the save out for good)
      serv = 0; card = 0; ring = 1000000; ringlines = 0; vw = 0; cap = 0; post = 0; blk = 0; p0 = 0; p6 = 0; #(1000.0 * quiet);
      if (writes == 0) $display("host: allc %b sizes %b a_state %0d tst %0d pend %b try %0d ready %b wr %b cmd %h type %0d ln %0d", allc, host.sizes_valid, host.a_state, host.tst, host.sv_pend, host.sv_try, sv_ready, h_wr, j2_v, host.save_type, ln);
      if (W0 != 0) $display("takes %0d, their ports and clocks %h", tn, tsum);
      $display("WHOLE | writes %0d, of them wrong %0d | counted as written %0d, wrong then %0d | the file at the end: %0d words wrong | too soon %0d", writes, badw, counted, cwrong, filebad(), over);
      if (chip.errors != 0) $display("CHIP ERRORS %0d", chip.errors);
      $finish;
    end
    $display("%s | fifo max %0d/64 lost %0d | save bad %0d dry %0d least ahead %0d | of %0d words | wait max %.1f us | urgent %.1f%% longest %.1f us | chain fill max %0d ring lines %0d | capture line %0d, bottom line %0d (late %0d) clk_sys | capture lines not done in a line %0d of %0d (%0d words) | cache reads %0d longest %0d clk_bus | takes %0d %0d %0d %0d %0d",
      job == 0 ? "WRITE" : "SAVE", fmax, lost, bad, dry, least, words, w1m * 0.00995, 100.0 * hotn / memn, hrm * 0.00995, fillm, rgdone, cworst, vworst, vlate, clate, capn_l, cleft, creads, cwm, tk[0], tk[1], tk[2], tk[3], tk[6]);
    if (W0 != 0) $display("takes %0d, their ports and clocks %h", tn, tsum);
    if (chip.errors != 0) $display("CHIP ERRORS %0d", chip.errors);
    $finish;
  end
endmodule
