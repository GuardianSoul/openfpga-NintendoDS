// nds_sdram_bus WX (core_top_ds SDB_WX: waiting flags of ports 1 and 3 from registers) against WX 0. Two arbiters, each with its controller and
// SDRAM chip, at the card's settings, on one set of ports (the real nds_sdram_xport and nds_sdram_bport with random requests on all six), one
// write chain and one set of hurry and hot flags, all random too: every output and every pin on every clk_mem. The first arbiter's takes drive the
// ports. Rates change every PH clocks, from off to back to back. Clocks: clk_mem 10 ns, clk_sys 15, clk_bus 30 from aligned edges (the PLL's)
`timescale 1ns/1ps
module tb_hotw_eq #(parameter integer WXB = 10, W0 = 1);
  localparam integer NP = 7, PH = 3000;
  logic clk_sys = 0, clk_mem = 0, clk_bus = 0;
  always #7.5 clk_sys = !clk_sys; always #5 clk_mem = !clk_mem; always #15 clk_bus = !clk_bus;
  logic init = 1, rst = 1, run = 0; integer seed = 1, clocks = 1000000;
  wire [NP-1:0] p_valid, p_we, p_take, p_w; wire [NP*24-1:0] p_addr; wire [NP*4-1:0] p_n, p_be; wire [NP*32-1:0] p_wdata; wire [31:0] p_wd; wire [NP-1:0] p_nx;

  function automatic integer rate(); case ($urandom % 5) 0: return -1; 1: return 500; 2: return 60; 3: return 12; default: return 2; endcase endfunction
  // an address in a few rows of every bank, so that rows are hit, closed and refreshed; now and then anywhere
  function automatic logic [23:0] adr(); automatic logic [23:0] r = 24'($urandom); return $urandom % 8 == 0 ? r : {r[23], 2'(r[22:21]), 8'd0, 3'(r[12:10]), r[9:0]}; endfunction
  integer rt [NP]; integer rc = 0, hc = 0; logic [2:0] hotm = 0;
  // ---- the clk_sys ports: 0 video (4 words), 2 VRAM (8, a write's one), 4 (4), 6 the ring (8)
  logic [NP-1:0] q = 0, qw = 0, qq = 0; logic [23:0] qa [NP]; logic [31:0] qd [NP]; logic [3:0] qb [NP]; integer qg [NP]; logic qh = 0, qhot = 0; wire [NP-1:0] ack; wire vs_hot;
  initial for (int i = 0; i < NP; i++) begin rt[i] = -1; qg[i] = 0; qa[i] = 0; qd[i] = 0; qb[i] = 0; end
  always @(posedge clk_sys) if (run) for (int p = 0; p < NP; p += 2) begin
    if (ack[p]) begin q[p] <= 0; qg[p] <= rt[p] <= 2 ? $urandom % 3 : $urandom % rt[p]; end
    else if (!q[p] && rt[p] >= 0) begin
      if (qg[p] > 0) qg[p] <= qg[p] - 1;
      else begin
        automatic logic [23:0] a = adr(); automatic logic w = p != 6 && $urandom % 4 == 0;
        q[p] <= 1; qw[p] <= w; qq[p] <= $urandom % 3 != 0; qa[p] <= p == 0 || p == 4 ? {a[23:2], 2'b00} : {a[23:3], 3'b000}; qd[p] <= $urandom; qb[p] <= 4'($urandom); if (p == 2) begin qh <= $urandom; qhot <= $urandom; end
      end
    end
  end
  genvar g;
  generate for (g = 0; g < NP; g = g + 2) begin : x
    nds_sdram_xport #(.QW(g == 0 || g == 4 ? 4 : 8), .SHARED(1), .RREG(0)) u (.clk_sys, .clk_mem, .s_half(g == 2 && qh), .s_hot(g == 2 && qhot), .m_hot(), .reset(rst), .s_req(q[g]), .s_we(qw[g]), .s_quad(qq[g]),
      .s_addr(qa[g]), .s_wdata(qd[g]), .s_be(qb[g]), .s_ack(ack[g]), .s_rvalid(), .s_rdata(), .m_valid(p_valid[g]), .m_nx(p_nx[g]), .m_we(p_we[g]), .m_addr(p_addr[g*24 +: 24]), .m_n(p_n[g*4 +: 4]),
      .m_wdata(p_wdata[g*32 +: 32]), .m_be(p_be[g*4 +: 4]), .m_take(p_take[g]), .w_valid(1'b0), .w_data(32'd0));
  end endgenerate
  assign vs_hot = x[2].u.b_hot;
  // ---- the clk_bus ports: 1 the bridge's words (SYNC_TAKE), 3 the ROM cache's and the save's
  logic [1:0] c = 0, cw = 0, cq = 0; wire [1:0] cr; logic [23:0] ca [2]; logic [31:0] cd [2]; logic [3:0] cb [2]; integer cg [2];
  initial for (int i = 0; i < 2; i++) begin cg[i] = 0; ca[i] = 0; cd[i] = 0; cb[i] = 0; end
  always @(posedge clk_bus) if (run) for (int i = 0; i < 2; i++) begin
    automatic integer r = rt[2 * i + 1];
    if (cr[i]) begin c[i] <= 0; cg[i] <= r <= 2 ? $urandom % 2 : $urandom % r; end
    else if (!c[i] && r >= 0) begin
      if (cg[i] > 0) cg[i] <= cg[i] - 1;
      else begin automatic logic [23:0] a = adr(); c[i] <= 1; cw[i] <= i == 0 ? $urandom % 8 != 0 : $urandom % 8 == 0; cq[i] <= $urandom; ca[i] <= {a[23:2], 2'b00}; cd[i] <= $urandom; cb[i] <= 4'($urandom); end
    end
  end
  nds_sdram_bport #(.SHARED(1), .SYNC_TAKE(1)) b1 (.clk_bus, .clk_mem, .reset(rst), .c_valid(c[0]), .c_write(cw[0]), .c_quad(cq[0]), .c_addr(ca[0]), .c_wdata(cd[0]), .c_be(cb[0]), .c_ready(cr[0]), .r_valid(), .r_data(),
    .m_valid(p_valid[1]), .m_nx(p_nx[1]), .m_we(p_we[1]), .m_addr(p_addr[24 +: 24]), .m_n(p_n[4 +: 4]), .m_wdata(p_wdata[32 +: 32]), .m_be(p_be[4 +: 4]), .m_take(p_take[1]), .w_valid(1'b0), .w_data(32'd0));
  nds_sdram_bport #(.SHARED(1)) b3 (.clk_bus, .clk_mem, .reset(rst), .c_valid(c[1]), .c_write(cw[1]), .c_quad(cq[1]), .c_addr(ca[1]), .c_wdata(cd[1]), .c_be(cb[1]), .c_ready(cr[1]), .r_valid(), .r_data(),
    .m_valid(p_valid[3]), .m_nx(p_nx[3]), .m_we(p_we[3]), .m_addr(p_addr[72 +: 24]), .m_n(p_n[12 +: 4]), .m_wdata(p_wdata[96 +: 32]), .m_be(p_be[12 +: 4]), .m_take(p_take[3]), .w_valid(1'b0), .w_data(32'd0));
  assign p_valid[5] = 0, p_we[5] = 0, p_nx[5] = 0, p_addr[120 +: 24] = 0, p_n[20 +: 4] = 0, p_wdata[160 +: 32] = 0, p_be[20 +: 4] = 0;
  // ---- the write chain's head, runs of words one after the other; the flags
  logic bw_v = 0; logic [23:0] bw_a = 0; logic [31:0] bw_d = 0; logic [1:0] bw_h = 3; wire bw_rd; integer bl = 0, bwr = -1, bg = 0;
  always @(posedge clk_mem) if (run && (!bw_v || bw_rd)) begin
    if (bwr < 0 || bg > 0) begin bw_v <= 0; if (bg > 0) bg <= bg - 1; end
    else begin
      bw_v <= 1; bw_d <= $urandom; bw_h <= $urandom % 6 == 0 ? 2'($urandom) : 2'b11;
      if (bl > 0) begin bw_a <= bw_a + 1'b1; bl <= bl - 1; end else begin bw_a <= adr(); bl <= $urandom % ($urandom % 3 == 0 ? 80 : 9); end
      if ($urandom % (bwr <= 2 ? 40 : 4) == 0) bg <= $urandom % (bwr + 1);
    end
  end
  logic hot0 = 0; logic [1:0] vwh = 0, hz2 = 0, hzr = 0; logic h2 = 0, h6 = 0, own_m = 0;
  always @(posedge clk_sys) if (run) begin
    case (hotm) 0: hot0 <= 0; 1, 2: hot0 <= 1; default: if ($urandom % (hotm == 3 ? 8 : 120) == 0) hot0 <= !hot0; endcase
    if ($urandom % 90 == 0) h2 <= !h2; if ($urandom % 200 == 0) h6 <= !h6;
  end
  always @(posedge clk_mem) begin vwh <= {vwh[0], hot0}; hz2 <= {hz2[0], h2}; hzr <= {hzr[0], h6}; if (run && $urandom % (hc % 3 == 0 ? 3 : 60) == 0) own_m <= !own_m; end
  always @(posedge clk_mem) if (run) begin rc <= rc + 1; if (rc % PH == 0) begin for (int i = 0; i < NP; i++) rt[i] = rate(); bwr = rate(); hotm = 3'($urandom % 5); hc = $urandom; end end
  wire [NP-1:0] hur = {hzr[1], 3'b000, hz2[1] || vs_hot, 2'b00}, cut = ~{4'b0000, !hz2[1] && vs_hot && hc[4], 2'b00}, hotw = {3'b000, own_m, 3'b010};

  // ---- the two arbiters
  wire [1:0] ready, late, rdb, cke, sclk, nwe, nras, ncas; wire [12:0] a [2]; wire [1:0] ba [2], dqm [2]; wire [NP-1:0] tk [2], wv [2]; wire [31:0] wd [2]; wire [1:0] err;
  generate for (g = 0; g < 2; g = g + 1) begin : d
    wire [15:0] dq;
    nds_sdram_bus #(.W0(W0), .WX(g == 0 ? 0 : WXB), .RT_LFSR(1), .BMAP(1), .AHEAD(1), .HOT(1), .N(NP), .OPEN(1), .OUT_REG(1), .OB_M10K(0), .HURRY(1), .WRAP(0), .WREG(0), .RV(6)) bus (
      .m_hurry(hur), .m_cut(cut), .m_first(7'h40), .m_hotw(hotw), .clk(clk_mem), .init, .ready(ready[g]), .m_valid(p_valid), .m_nx0(p_nx[0]), .m_nx(p_nx), .m_we(p_we), .m_addr(p_addr), .m_n(p_n), .m_wdata(p_wdata),
      .m_be(p_be), .m_take(tk[g]), .w_valid(wv[g]), .w_data(wd[g]), .ref_late(late[g]), .bw_hot(vwh[1]), .bw_valid(bw_v), .bw_addr(bw_a), .bw_data(bw_d), .bw_he(bw_h), .bw_read(rdb[g]),
      .SDRAM_DQ(dq), .SDRAM_A(a[g]), .SDRAM_BA(ba[g]), .SDRAM_DQML(dqm[g][0]), .SDRAM_DQMH(dqm[g][1]), .SDRAM_nWE(nwe[g]), .SDRAM_nRAS(nras[g]), .SDRAM_nCAS(ncas[g]), .SDRAM_CKE(cke[g]), .SDRAM_CLK(sclk[g]));
    wire #2.0 chip_clk = sclk[g];
    sdram_chip_model #(.CAS(3), .T_AC(6.0), .T_OH(2.5), .T_RET(2.0)) chip (.clk(chip_clk), .cke(cke[g]), .ncs(1'b0), .nras(nras[g]), .ncas(ncas[g]), .nwe(nwe[g]), .a(a[g]), .ba(ba[g]), .dqm(dqm[g]), .dq(dq));
    assign err[g] = chip.errors != 0;
  end endgenerate
  assign p_take = tk[0], p_w = wv[0], p_wd = wd[0], bw_rd = rdb[0];

  // ---- every output on every clock; how often port 1 or 3 alone held a hot chain back
  longint n = 0, bad = 0, h1 = 0, h3 = 0, hs = 0, chw = 0; integer t [NP]; initial for (int i = 0; i < NP; i++) t[i] = 0;
  wire idle = d[0].bus.mc.st == 3'd1 && d[0].bus.mc.gap == 0; wire [NP-1:0] wt = p_valid & ~p_take;
  always @(negedge clk_mem) if (!init) begin
    n <= n + 1;
    if ({ready[0], tk[0], late[0], rdb[0], wv[0], a[0], ba[0], dqm[0], nwe[0], nras[0], ncas[0]} !== {ready[1], tk[1], late[1], rdb[1], wv[1], a[1], ba[1], dqm[1], nwe[1], nras[1], ncas[1]}
        || d[0].dq !== d[1].dq || wv[0] != 0 && wd[0] !== wd[1]) begin
      if (bad == 0) $display("first difference at clock %0d: takes %b %b, bw_read %b %b, command %b%b%b %b%b%b, a %h %h, words %b %b", n, tk[0], tk[1], rdb[0], rdb[1], nras[0], ncas[0], nwe[0], nras[1], ncas[1], nwe[1], a[0], a[1], wv[0], wv[1]);
      bad <= bad + 1;
    end
    for (int i = 0; i < NP; i++) if (tk[0][i]) t[i] <= t[i] + 1;
    if (rdb[0]) chw <= chw + 1;
    if (run && vwh[1] && bw_v && idle && !wt[0]) begin if (wt[1] && !(wt[3] && own_m)) h1 <= h1 + 1; if (wt[3] && own_m && !wt[1]) h3 <= h3 + 1; if (wt[3] && !own_m && !wt[1]) hs <= hs + 1; end
  end
  initial begin
    void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("clocks=%d", clocks)); void'($urandom(seed));
    #300; @(posedge clk_bus); init = 0; wait (ready[0]); repeat (10) @(posedge clk_bus); rst = 0; repeat (100) @(posedge clk_sys); run = 1;
    while (n < clocks && bad < 50) @(posedge clk_mem);
    $display("hotw_eq WX %0d seed %0d: %0d clk_mem, takes %0d %0d %0d %0d %0d - %0d, %0d chain words; a hot chain held back in idle by port 1 alone %0d, port 3 alone %0d clocks, let past port 3's other reads %0d: %0d different %s%s",
      WXB, seed, n, t[0], t[1], t[2], t[3], t[4], t[6], chw, h1, h3, hs, bad, bad == 0 ? "EQUIVALENT" : "DIFFERENT", err != 0 ? " CHIP ERRORS" : "");
    $finish;
  end
endmodule
