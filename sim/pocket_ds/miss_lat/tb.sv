// A 2D/3D block miss through the VRAM path, stage by stage (plan-next 16.20): nds_vram's g port -> nds_vm_split ->
// nds_sdram_xport (clk_sys -> clk_mem) -> nds_sdram_bus / nds_sdram_mc (card OPEN 1, OUT_REG 1) -> the SDRAM chip
// model (board delays as tb_sdram_mc) -> nds_sdram_words (clk_mem -> clk_sys) -> nds_vram -> g_rvalid.
// clk_sys 15 ns and clk_mem 10 ns from aligned edges (the PLL's 3:2). +load: port 0 reads and write-chain words in
// the background. Every block's words are checked against the chip contents (a shadow of every write).
`timescale 1ns/1ps
module tb_miss_lat #(parameter integer RLAT = 0, BMAP = 0, AHEAD = 0, BF = 2, HB = 0);
  import gpu2d_pkg::*;
  logic clk_sys = 0, clk_mem = 0; always #7.5 clk_sys = !clk_sys; always #5 clk_mem = !clk_mem;
  logic rst = 1, init = 1;
  integer t_sys = 0; always @(posedge clk_sys) t_sys <= t_sys + 1;

  // ---- nds_vram (card parameters, rc055)
  logic g_half = 0; logic [1:0] g_word = 0; wire vm_half;   // HB: +half=P: P % of the stream's blocks are 16 bytes
  logic g_req = 0; blk_t g_blk = 0; wire g_ack, g_rvalid; wire [63:0] g_rdata;
  wire vm_req, vm_we, vm_blk, vm_tex; wire [20:2] vm_addr; wire [3:0] vm_be; wire [31:0] vm_wdata; wire vm_ack, vm_rvalid; wire [31:0] vm_rdata;
  wire cw_valid; wire [23:0] cw_addr; wire [31:0] cw_data; wire [1:0] cw_he;
  nds_vram #(.CAP_CHAIN(1), .VR_POST(1), .VR_RDB(1), .VR_PASS(1), .VR_WB(1), .VR_WBQ(16), .VR_HITB(1), .VR_HPAIR(1),
    .VR_CWF(1), .VR_YIELD(1), .VR_PF(1), .VR_PFS(1), .VR_PH(1), .RB_M10K(1), .VR_RFIX(3), .VR_BF(BF), .VR_HB(HB)) dut (
    .clk(clk_sys), .rst, .vramcnt(72'h0000000000_80808080),
    .c_req(1'b0), .c_cpu(1'b0), .c_dma(1'b0), .c_we(1'b0), .c_addr(22'd0), .c_be(4'd0), .c_wdata(32'd0), .c_ack(), .c_rdata(),
    .g_req, .g_blk, .g_half, .vm_half, .g_word(g_word), .g_ack, .g_rvalid, .g_rdata,
    .cap_we(1'b0), .cap_addr(18'd0), .cap_data(16'd0), .cap_ready(),
    .cw_valid, .cw_addr, .cw_data, .cw_he, .cw_ack(1'b0), .cw_drained(1'b1), .cw_fill(7'd0), .cw_pcnt(7'd0),
    .sv_req(1'b0), .sv_we(1'b0), .sv_addr(19'd0), .sv_be(4'd0), .sv_wdata(32'd0), .sv_ack(), .sv_rdata(),
    .vm_req, .vm_we, .vm_blk, .vm_tex, .vm_addr, .vm_be, .vm_wdata, .vm_ack, .vm_rvalid, .vm_rdata, .vramstat());
  wire vs_req, vs_we, vs_quad, vs_ack, vs_rvalid; wire [23:0] vs_addr; wire [31:0] vs_wdata, vs_rdata; wire [3:0] vs_be;
  nds_vm_split #(.BASE_W(24'h0), .OCT(1)) x_vsplit (.clk(clk_sys), .reset(rst), .vm_req, .vm_we, .vm_blk, .vm_addr, .vm_be,
    .vm_wdata, .vm_ack, .vm_rvalid, .vm_rdata, .s_req(vs_req), .s_we(vs_we), .s_quad(vs_quad), .s_addr(vs_addr),
    .s_wdata(vs_wdata), .s_be(vs_be), .s_ack(vs_ack), .s_rvalid(vs_rvalid), .s_rdata(vs_rdata));

  // ---- the SDRAM bus: port 0 background reads (clk_sys), port 1 idle, port 2 VRAM
  localparam integer N = 3;
  wire [N-1:0] p_valid, p_we, p_take, p_w; wire [N*24-1:0] p_addr; wire [N*4-1:0] p_n, p_be; wire [N*32-1:0] p_wdata; wire [31:0] p_wd;
  wire [N-1:0] ws_v; wire [31:0] ws_d;
  nds_sdram_xport #(.QW(8), .SHARED(1), .RREG((RLAT & 2) == 0)) x_vram (.clk_sys, .clk_mem, .s_half(vm_half), .s_hot(1'b0), .m_hot(), .reset(rst),
    .s_req(vs_req), .s_we(vs_we), .s_quad(vs_quad), .s_addr(vs_addr), .s_wdata(vs_wdata), .s_be(vs_be),
    .s_ack(vs_ack), .s_rvalid(vs_rvalid), .s_rdata(vs_rdata),
    .m_valid(p_valid[2]), .m_we(p_we[2]), .m_addr(p_addr[71:48]), .m_n(p_n[11:8]), .m_wdata(p_wdata[95:64]),
    .m_be(p_be[11:8]), .m_take(p_take[2]), .w_valid(ws_v[2]), .w_data(ws_d));
  logic b_req = 0; logic [23:0] b_addr = 0; wire b_ack, b_rv; wire [31:0] b_rd;
  nds_sdram_xport #(.QW(8), .SHARED(1), .RREG((RLAT & 2) == 0)) x_bg (.clk_sys, .clk_mem, .s_half(1'b0), .s_hot(1'b0), .m_hot(), .reset(rst),
    .s_req(b_req), .s_we(1'b0), .s_quad(1'b1), .s_addr(b_addr), .s_wdata(32'd0), .s_be(4'hF),
    .s_ack(b_ack), .s_rvalid(b_rv), .s_rdata(b_rd),
    .m_valid(p_valid[0]), .m_we(p_we[0]), .m_addr(p_addr[23:0]), .m_n(p_n[3:0]), .m_wdata(p_wdata[31:0]),
    .m_be(p_be[3:0]), .m_take(p_take[0]), .w_valid(ws_v[0]), .w_data(ws_d));
  assign p_valid[1] = 1'b0; assign p_we[1] = 1'b0; assign p_addr[47:24] = 24'd0; assign p_n[7:4] = 4'd0;
  assign p_wdata[63:32] = 32'd0; assign p_be[7:4] = 4'd0;
  nds_sdram_words #(.N(N), .SEL(3'b101), .A(4), .RS((RLAT & 1) != 0 ? 1 : 2)) words_sys (.clk_mem, .w_valid(p_w), .w_data(p_wd), .rclk(clk_sys), .o_valid(ws_v), .o_data(ws_d));
  // the write chain (x_vwr's head): background words, clk_mem, far from the read addresses
  logic [57:0] bq [$]; wire bw_valid = bq.size() != 0; wire [57:0] bw_head = bw_valid ? bq[0] : 58'd0; wire bw_read;
  always @(posedge clk_mem) if (bw_read) void'(bq.pop_front());
  wire [15:0] dq; wire [12:0] a; wire [1:0] ba, dqm; wire nwe, nras, ncas, cke, sclk; wire ready;
  nds_sdram_bus #(.N(N), .OPEN(1), .OUT_REG(1), .OB_M10K(0), .HURRY(0), .WRAP(0), .WREG((RLAT & 4) == 0 ? 1 : 0), .RV(-1), .BMAP(BMAP), .AHEAD(AHEAD)) sdram (
    .m_hurry(3'd0), .m_cut(3'b111), .m_first(3'd0), .m_hotw(3'd0), .clk(clk_mem), .init, .ready,
    .m_valid(p_valid), .m_we(p_we), .m_addr(p_addr), .m_n(p_n), .m_wdata(p_wdata), .m_be(p_be), .m_take(p_take),
    .w_valid(p_w), .w_data(p_wd), .ref_late(),
    .bw_valid, .bw_addr(bw_head[55:32]), .bw_data(bw_head[31:0]), .bw_he(bw_head[57:56]), .bw_read,
    .SDRAM_DQ(dq), .SDRAM_A(a), .SDRAM_BA(ba), .SDRAM_DQML(dqm[0]), .SDRAM_DQMH(dqm[1]),
    .SDRAM_nWE(nwe), .SDRAM_nRAS(nras), .SDRAM_nCAS(ncas), .SDRAM_CKE(cke), .SDRAM_CLK(sclk));
  wire #2.0 chip_clk = sclk;
  sdram_chip_model #(.CAS(3), .T_AC(6.0), .T_OH(2.5), .T_RET(2.0)) chip (.clk(chip_clk), .cke, .ncs(1'b0), .nras, .ncas, .nwe, .a, .ba, .dqm, .dq);

  // ---- stage stamps (ns) for the one block in flight
  real t_req, t_gblk, t_sack, t_mv, t_grant, t_take, t_rv0, t_rvl, t_wvl, t_ovl, t_srvl, t_vrl, t_g0, t_gl;
  integer nrv = 0, nwv = 0, nov = 0, nsr = 0, nvr = 0, ng = 0; logic live = 0;
  always @(posedge clk_sys) if (live) begin
    if (dut.st == dut.S_GBLK && t_gblk < 0) t_gblk = $realtime;
    if (vs_ack && t_sack < 0) t_sack = $realtime;
    if (ws_v[2]) begin nov++; if (nov == 8) t_ovl = $realtime; end
    if (vs_rvalid) begin nsr++; if (nsr == 8) t_srvl = $realtime; end
    if (vm_rvalid) begin nvr++; if (nvr == 8) t_vrl = $realtime; end
    if (g_rvalid) begin ng++; if (ng == 1) t_g0 = $realtime; if (ng == 4) t_gl = $realtime; end
  end
  always @(posedge clk_mem) if (live) begin
    if (p_valid[2] && t_mv < 0) t_mv = $realtime;
    if (sdram.g_v && sdram.g == 2 && t_grant < 0) t_grant = $realtime;
    if (p_take[2] && t_take < 0) t_take = $realtime;
    if (sdram.r_valid && sdram.own[sdram.own_r] == 2) begin nrv++; if (nrv == 1) t_rv0 = $realtime; if (nrv == 8) t_rvl = $realtime; end
    if (p_w[2]) begin nwv++; if (nwv == 8) t_wvl = $realtime; end
  end
  // shadow: the chip's words (the bench writes VRAM only through the chip model's backdoor-free path: background
  // chain words go elsewhere, so VRAM keeps the pattern the bench wrote at start)
  function automatic logic [31:0] pat(input integer w); return 32'h1357_0000 ^ (w * 32'h0001_0203); endfunction
  integer errors = 0;
  integer cur_blk = 0; logic [31:0] got [8]; integer gi = 0;
  always @(posedge clk_sys) if (g_rvalid && live) begin got[gi] = g_rdata[31:0]; got[gi+1] = g_rdata[63:32]; gi = gi + 2; end

  real s_gblk = 0, s_sack = 0, s_mv = 0, s_grant = 0, s_take = 0, s_rv0 = 0, s_rvl = 0, s_wvl = 0, s_ovl = 0, s_srvl = 0, s_vrl = 0, s_gl = 0;
  integer nblk = 0;
  task automatic block(input integer bi);
    t_gblk = -1; t_sack = -1; t_mv = -1; t_grant = -1; t_take = -1; t_rv0 = -1; t_rvl = -1; t_wvl = -1; t_ovl = -1; t_srvl = -1;
    t_vrl = -1; t_g0 = -1; t_gl = -1; nrv = 0; nwv = 0; nov = 0; nsr = 0; nvr = 0; ng = 0; gi = 0; cur_blk = bi;
    @(negedge clk_sys); g_blk = {SP_LCDC, 1'b0, 14'(bi)}; g_req = 1; live = 1; t_req = $realtime + 7.5;   // seen at the next edge
    do @(posedge clk_sys); while (!g_ack);
    @(negedge clk_sys); g_req = 0;
    while (ng < 4) @(posedge clk_sys);
    repeat (4) @(posedge clk_sys); live = 0;
    for (int k = 0; k < 8; k++) if (got[k] !== pat(bi * 8 + k)) begin
      errors++; $display("DATA block %0d word %0d: got %h want %h", bi, k, got[k], pat(bi * 8 + k));
    end
    s_gblk += t_gblk - t_req; s_sack += t_sack - t_req; s_mv += t_mv - t_req; s_grant += t_grant - t_req; s_take += t_take - t_req;
    s_rv0 += t_rv0 - t_req; s_rvl += t_rvl - t_req; s_wvl += t_wvl - t_req; s_ovl += t_ovl - t_req; s_srvl += t_srvl - t_req;
    s_vrl += t_vrl - t_req; s_gl += t_gl - t_req; nblk++;
  endtask

  // +stream: blocks asked for back to back (as many in flight as VR_BF lets), every word checked in order: the
  // throughput a run of 3D misses sees. +span=S: random blocks of S (512: 16 KiB, sixteen 1 KiB rows)
  integer sq [$], sn [$]; integer half = 0;   // first word, words
  integer sk = 0, sdone = 0, span = 512; logic stream = 0;
  always @(posedge clk_sys) if (stream && g_rvalid) begin
    for (int h = 0; h < 2; h++) if (g_rdata[h*32 +: 32] !== pat(sq[0] + sk * 2 + h)) begin errors++; if (errors < 5) $display("DATA stream block %0d word %0d: got %h want %h (t %0t)", sq[0], sk * 2 + h, g_rdata[h*32 +: 32], pat(sq[0] + sk * 2 + h), $time); end
    if (sk * 2 + 2 == sn[0]) begin sk = 0; sdone++; void'(sq.pop_front()); void'(sn.pop_front()); end else sk++;
  end
  task automatic do_stream(input integer n);
    integer t0, bi;
    stream = 1; t0 = t_sys; @(negedge clk_sys);
    for (int b = 0; b < n; b++) begin
      bi = $urandom % span; g_half = ($urandom % 100) < half; g_word = g_half ? {1'($urandom), 1'b0} : 2'd0;
      sq.push_back(bi * 8 + g_word * 2); sn.push_back(g_half ? 4 : 8);
      g_blk = {SP_LCDC, 1'b0, 14'(bi)}; g_req = 1;
      do @(posedge clk_sys); while (!g_ack);
      @(negedge clk_sys); g_req = 0;
    end
    while (sdone < n) @(posedge clk_sys);
    g_half = 0; g_word = 0;
    $display("MISS_LAT STREAM half=%0d%% BMAP=%0d AHEAD=%0d BF=%0d load=%0d span=%0d: %.2f clk_sys a block (%0d blocks, errors %0d, chip errors %0d)", half, BMAP, AHEAD, BF, load, span, real'(t_sys - t0) / n, n, errors, chip.errors);
    stream = 0; repeat (20) @(posedge clk_sys);
  endtask

  // background: port 0 reads and chain words at a rate set by +load=<percent>
  integer load = 0;
  always @(posedge clk_sys) if (!rst && load != 0) begin
    if (b_ack) b_req <= 0;
    else if (!b_req && ($urandom % 100) < load / 6) begin b_req <= 1; b_addr <= 24'h100000 + 24'(($urandom % 4096) * 8); end
  end
  always @(posedge clk_mem) if (!init && load != 0 && ($urandom % 100) < load / 4 && bq.size() < 64)
    bq.push_back({2'b11, 24'h200000 + 24'($urandom % 65536), 32'($urandom)});

  initial begin
    if (!$value$plusargs("load=%d", load)) load = 0;
    #100; init = 0;
    wait (ready);
    // VRAM contents: write the pattern through the controller's chain (the chip model starts unknown)
    for (int w = 0; w < 4096; w++) bq.push_back({2'b11, 24'(w), pat(w)});
    wait (bq.size() == 0); repeat (50) @(posedge clk_mem);
    rst = 0; repeat (20) @(posedge clk_sys);
    if ($value$plusargs("span=%d", span)) ;
    if ($value$plusargs("half=%d", half)) ;
    if ($test$plusargs("stream")) do_stream(4000);
    for (int b = 0; b < 400; b++) begin block((b * 37) % 512); repeat ($urandom % 9) @(posedge clk_sys); end
    $display("MISS_LAT RLAT=%0d load=%0d blocks=%0d errors=%0d (clk_sys from g_req, mean)", RLAT, load, nblk, errors);
    $display("  S_GBLK %.3f | s_ack %.3f | m_valid %.3f | grant %.3f | take %.3f | first beat %.3f | last beat %.3f",
      s_gblk/nblk/15, s_sack/nblk/15, s_mv/nblk/15, s_grant/nblk/15, s_take/nblk/15, s_rv0/nblk/15, s_rvl/nblk/15);
    $display("  w_valid last %.3f | words FIFO out last %.3f | xport s_rvalid last %.3f | vm_rvalid last %.3f | g_rvalid last %.3f",
      s_wvl/nblk/15, s_ovl/nblk/15, s_srvl/nblk/15, s_vrl/nblk/15, s_gl/nblk/15);
    if (errors != 0) $fatal(1, "MISS_LAT_FAIL"); $finish;
  end
  initial begin #20ms; $fatal(1, "TIMEOUT"); end
endmodule
