// nds_disp HBE (HBD's hold) with the real nds_disp and sys_dma: four text BGs on engine A, one on B, from a VRAM of changing speed
module tb_hbe;
  import gpu2d_pkg::*;
  parameter integer FRAMES = 8, HBE = 1, COPY = 128;
  logic clk = 0, rst = 1; always #5 clk = !clk;
  logic req = 0; logic [12:2] ad = 0; logic [31:0] wd = 0; wire vr_req, hbl, hbw; blk_t blk; logic vr_rv = 0; wire [8:0] vc;
  int n = 0, lat = 8; logic [2:0] b = 0; wire ack = vr_req && n == 0 && b == 0;
  always @(posedge clk) begin vr_rv <= 0; if (rst) begin n <= 0; b <= 0; end else if (ack) begin n <= lat; b <= 4; end else if (n != 0) n <= n - 1; else if (b != 0) begin vr_rv <= 1; b <= b - 1; end end
  nds_disp #(.HBD(1), .HBE(HBE != 0), .TEX_IDXW(7), .OTEX_IDXW(8)) d (.clk, .rst, .vram_wr(1'b0), .w_v(1'b0), .w_vis(6'd0), .w_arm7(1'b0), .w_vbl(1'b0), .w_chg(1'b0), .w_view(3'd0), .vw_v(1'b0), .vw_blk(18'd0),
    .l3d_go(), .l3d_line(), .l3d_raddr(), .l3d_rdata(32'd0), .io_req(req), .io_cpu(1'b0), .io_we(1'b1), .io_be(4'hF), .io_addr(ad), .io_wdata(wd), .io_rdata(),
    .powcnt1(16'h0203), .lcdc_ab(4'd0), .vcount(vc), .line_start(), .irq_vblank(), .irq_hblank(), .irq_vcount(), .dma_vblank(), .dma_hblank(hbl), .dma_hb_wait(hbw), .dma_dstart(), .dma_dstop(), .dma_mmstop(), .frame_start(),
    .vr_req, .vr_blk(blk), .vr_word(), .vr_ack(ack), .vr_rvalid(vr_rv), .vr_rdata(64'h0011_0022_0033_0044 + {4{16'(blk)}}),
    .cap_we(), .cap_addr(), .cap_data(), .cap_ready(1'b1), .pal_we(1'b0), .oam_we(1'b0), .po_waddr(9'd0), .po_wdata(32'd0), .po_be(4'd0), .pal_cq(), .oam_cre(1'b0), .oam_cgnt(), .oam_cq(),
    .px_valid(), .px_eng(), .px_line(), .px_x(), .px_rgb(), .eng_dark(2'd0), .stat_late(), .hurry2d(), .hurry2d_a(), .diag_d_ev(), .diag_d_bgmax(), .diag_v_start(), .diag_v_stop(), .diag_l2d_v(), .diag_l2d_line());
  logic cnt_we = 0; logic [31:0] cnt = 0; wire [7:0] en_q, dbg; wire m_req; logic m_ack = 0;
  sys_dma #(.FAST(1), .FILL1(1), .HBA(0)) dma (.clk, .rst, .cnt_we, .cpu(1'b0), .ch(2'd0), .be(4'hF), .wdata(cnt), .en_q, .reg_gnt(1'b1), .reg_raddr(), .reg_rd({32'h0600_0000, 32'h9640_0000 | 32'(COPY)}),
    .trig9({5'd0, hbl, 1'b0}), .hb_wait(hbw), .gx_low(1'b0), .stop9(7'd0), .trig7(3'd0), .m_req, .m_we(), .m_cpu(), .m_size32(), .m_addr(), .m_src(), .m_unit(), .m_dst(),
    .m_pair(), .m_ln(), .m_more(), .m_wdata(), .m_ack, .m_rdata(32'd0), .busy(), .irq9(), .irq7(), .dbg_run(dbg), .lat_lost());
  // a unit every 6 clocks: 128 of them take about 800, a line of 256 pixels as Golden Sun's title copies it
  integer BUSY = 4;     // (8: a busy memory)
  int mg = 0; always @(posedge clk) begin m_ack <= 0; if (rst || m_ack) mg <= 0; else if (m_req && mg < BUSY) mg <= mg + 1; else if (m_req) m_ack <= 1; end
  // A line's pulse may come once the BG jobs of that line are done, or at the next HBlank; never because the line before it has ended.
  // And no pulse may find the channel still running: that start is lost.
  longint cyc = 0; int lq [$], l, errs = 0, early = 0, lost = 0, npulse = 0, nforce = 0, nrunl = 0, bdone = -1, cur = -1, nlate = 0; logic bbq = 0, f_q = 0;
  always @(posedge clk) if (!rst) begin
    cyc++; f_q <= d.t_hbl; bbq <= d.bg_busy;
    if (d.bg_start && d.bg_eng) cur = int'(d.bg_line);
    if (bbq && !d.bg_busy && cur >= 0) begin bdone = cur; cur = -1; end      // engine B's BG job, the line's last
    if (hbl) begin
      npulse++; if (lq.size() == 0) begin errs++; $display("a pulse without an HBlank at line %0d", vc); end
      else begin
        l = lq.pop_front(); if (f_q) nforce++; if (int'(vc) != l) nlate++;
        if (!f_q && bdone != l) begin early++; if (early < 4) $display("EARLY: line %0d's pulse in line %0d at clock %0d, line %0d is the last one drawn", l, vc, d.hc, bdone); end
        if (en_q[0] && dbg[0]) begin lost++; if (lost < 4) $display("LOST: line %0d's start in line %0d at clock %0d, the copy before still runs", l, vc, d.hc); end
      end
    end
    if (f_q_hbl()) lq.push_back(int'(vc));
  end
  int lt = 0; always @(posedge clk) if (lt == 0) begin lt <= $urandom_range(300, 2500); lat <= $urandom_range(0, 9) < 5 ? $urandom_range(0, 12) : $urandom_range(12, SLOW); end else lt <= lt - 1;     // the VRAM's speed changes within a line
  int runc = 0, runs = 0; longint rsum = 0; logic rq = 0; always @(posedge clk) begin rq <= dbg[0]; if (dbg[0]) rsum++; if (dbg[0] && !rq) runs++; end      // the copies and their length
  function automatic bit f_q_hbl(); return d.t_hbl && vc < 192; endfunction
  task automatic io(input logic [12:0] a, input logic [31:0] x); ad = a[12:2]; wd = x; req = 1; @(negedge clk); req = 0; endtask
  integer SLOW = 100;
  initial begin
    void'($value$plusargs("slow=%d", SLOW)); void'($value$plusargs("busy=%d", BUSY)); repeat (60) @(negedge clk);
    repeat (4) @(negedge clk); rst = 0; @(negedge clk);
    for (int g = 0; g < 2; g++) begin io({g[0], 12'h000}, g == 1 ? 32'h0001_0100 : 32'h0001_0F00);     // (engine A four layers, B one)
      io({g[0], 12'h008}, 32'h0104_0000); io({g[0], 12'h00C}, 32'h030C_0208); end
    cnt_we = 1; cnt = 32'h9640_0000 | COPY; cnt[29:27] = 3'd2; cnt[25] = 1; @(negedge clk); cnt_we = 0;
    for (int f = 0; f < FRAMES; f++) for (int i = 0; i < 263; i++) begin
      while (d.hc < 3000 || d.hc > 3100) @(negedge clk); while (d.hc >= 3000 && d.hc <= 3100) @(negedge clk);
    end
    $display("CHECK HBE=%0d SLOW %0d: pulses %0d, %0d in the next line, %0d at the next HBlank; early %0d, starts lost %0d, errors %0d; %0d copies of %0d clocks", HBE, SLOW, npulse, nlate, nforce, early, lost, errs, runs, runs == 0 ? 0 : rsum / runs);
    if (nforce < 20 || !en_q[0]) $display("NOT EXERCISED");
    $display("%s", early + lost + errs == 0 ? "HBE PASS" : "HBE FAIL"); $finish;
  end
endmodule
