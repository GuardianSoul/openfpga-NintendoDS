// sys_dma HBA behind the real nds_disp (HBD 1): both engines draw four text BGs from a VRAM of changing speed, so that a line's HBlank DMA
// pulse comes from before the next line's start up to the HBlank after it. Channel 0 (HBlank, repeat) is stopped and enabled again at
// random clocks, most of them between an HBlank and its pulse, line 191's in VBlank too (the VBlank handler that arms the next frame's
// table). The channel's own transfers must follow the DS's rule, from the true HBlanks: one for every visible line's HBlank that found it
// enabled, none for another. A transfer is counted where its pulse comes.
module tb_disp_dma;
  import gpu2d_pkg::*;
  parameter integer FRAMES = 6, HBA = 1;
  logic clk = 0, rst = 1; always #5 clk = !clk;
  logic req = 0; logic [12:2] ad = 0; logic [31:0] wd = 0; wire vr_req, hbl, hbw; blk_t blk; logic vr_rv = 0; wire [8:0] vc;
  int n = 0, lat = 8; logic [2:0] b = 0; wire ack = vr_req && n == 0 && b == 0;
  always @(posedge clk) begin vr_rv <= 0; if (rst) begin n <= 0; b <= 0; end else if (ack) begin n <= lat; b <= 4; end else if (n != 0) n <= n - 1; else if (b != 0) begin vr_rv <= 1; b <= b - 1; end end
  nds_disp #(.HBD(1), .TEX_IDXW(7), .OTEX_IDXW(8)) d (.clk, .rst, .vram_wr(1'b0), .w_v(1'b0), .w_vis(6'd0), .w_arm7(1'b0), .w_vbl(1'b0), .w_chg(1'b0), .w_view(3'd0), .vw_v(1'b0), .vw_blk(18'd0),
    .l3d_go(), .l3d_line(), .l3d_raddr(), .l3d_rdata(32'd0), .io_req(req), .io_cpu(1'b0), .io_we(1'b1), .io_be(4'hF), .io_addr(ad), .io_wdata(wd), .io_rdata(),
    .powcnt1(16'h0203), .lcdc_ab(4'd0), .vcount(vc), .line_start(), .irq_vblank(), .irq_hblank(), .irq_vcount(), .dma_vblank(), .dma_hblank(hbl), .dma_hb_wait(hbw), .dma_dstart(), .dma_dstop(), .dma_mmstop(), .frame_start(),
    .vr_req, .vr_blk(blk), .vr_word(), .vr_ack(ack), .vr_rvalid(vr_rv), .vr_rdata(64'h0011_0022_0033_0044 + {4{16'(blk)}}),
    .cap_we(), .cap_addr(), .cap_data(), .cap_ready(1'b1), .pal_we(1'b0), .oam_we(1'b0), .po_waddr(9'd0), .po_wdata(32'd0), .po_be(4'd0), .pal_cq(), .oam_cre(1'b0), .oam_cgnt(), .oam_cq(),
    .px_valid(), .px_eng(), .px_line(), .px_x(), .px_rgb(), .eng_dark(2'd0), .stat_late(), .hurry2d(), .hurry2d_a(), .diag_d_ev(), .diag_d_bgmax(), .diag_v_start(), .diag_v_stop(), .diag_l2d_v(), .diag_l2d_line());
  logic cnt_we = 0; logic [31:0] cnt = 0; wire [7:0] en_q, dbg; wire m_req; logic m_ack = 0;
  sys_dma #(.FAST(1), .FILL1(1), .HBA(HBA != 0)) dma (.clk, .rst, .cnt_we, .cpu(1'b0), .ch(2'd0), .be(4'hF), .wdata(cnt), .en_q, .reg_gnt(1'b1), .reg_raddr(), .reg_rd({32'h0600_0000, 32'h9640_0001}),
    .trig9({5'd0, hbl, 1'b0}), .hb_wait(hbw), .gx_low(1'b0), .stop9(7'd0), .trig7(3'd0), .m_req, .m_we(), .m_cpu(), .m_size32(), .m_addr(), .m_src(), .m_unit(), .m_dst(),
    .m_pair(), .m_ln(), .m_more(), .m_wdata(), .m_ack, .m_rdata(32'd0), .busy(), .irq9(), .irq7(), .dbg_run(dbg), .lat_lost());
  always @(posedge clk) m_ack <= !rst && m_req && !m_ack;
  // the true HBlanks still without their pulse: their clocks and lines
  longint cyc = 0, hq [$], ent = 0, h; int lq [$], l;
  int errs = 0, nrun = 0, nskip = 0, nvb = 0, nlate = 0, nforce = 0, npulse = 0; logic rq = 0, want = 0, hblq = 0;
  always @(posedge clk) if (!rst) begin
    cyc++; want = 0; hblq = hbl; rq = dbg[0];
    if (cyc == 100 && dma.mode[0] !== 3'd2 && en_q[0]) begin errs++; $display("the channel is not an HBlank one"); end
    if (hbl) begin
      npulse++;
      if (hq.size() == 0) begin errs++; $display("a pulse without an HBlank at line %0d", vc); end
      else begin
        h = hq.pop_front(); l = lq.pop_front(); want = en_q[0] && ent <= h;
        if (int'(vc) != l) nlate++; if (int'(vc) != l && d.hc > 3210) nforce++;
        if (en_q[0]) begin if (want) nrun++; else begin nskip++; if (l == 191 && vc == 192) nvb++; end end
      end
    end
    if (d.t_hbl && vc < 192) begin hq.push_back(cyc); lq.push_back(int'(vc)); if (hq.size() > 2) begin errs++; $display("HBlanks without pulses"); end end
    #1; if (hblq && !rq && dbg[0] !== want) begin errs++; if (errs < 9) $display("RUN_MISMATCH line %0d's pulse in line %0d at clock %0d: run %b, want %b", l, vc, d.hc, dbg[0], want); end
        if (!hblq && !rq && dbg[0]) begin errs++; $display("a run without a pulse"); end
  end
  task automatic io(input logic [12:0] a, input logic [31:0] x); ad = a[12:2]; wd = x; req = 1; @(negedge clk); req = 0; endtask
  task automatic cw(input bit e); logic was; was = en_q[0]; cnt_we = 1; cnt = {e, 31'h1640_0001}; @(posedge clk); #2; if (e && !was) ent = cyc; @(negedge clk); cnt_we = 0; @(negedge clk); endtask
  int r; logic [31:0] lay;
  initial begin
    repeat (4) @(negedge clk); rst = 0; @(negedge clk);
    for (int g = 0; g < 2; g++) begin io({g[0], 12'h000}, 32'h0001_0F00); io({g[0], 12'h008}, 32'h0104_0000); io({g[0], 12'h00C}, 32'h030C_0208); end
    for (int f = 0; f < FRAMES; f++) for (int i = 0; i < 263; i++) begin
      // stretches with nothing on (the pulse in its own line), and with four layers from a slow VRAM (the next line, or the next HBlank)
      if (i % 24 == 0) begin
        lat = i % 72 == 48 ? $urandom_range(150, 400) : $urandom_range(0, 40); lay = i % 72 == 0 ? 32'h0001_0000 : 32'h0001_0F00;
        while (d.hc < 3000 || d.hc > 3100) @(negedge clk);
        io(13'h0000, lay); io(13'h1000, lay);
      end
      while (d.hc < 3200 || d.hc > 3205) @(negedge clk);               // near this line's HBlank
      r = $urandom_range(0, 9);
      if (r < 6 || vc == 191) begin
        cw(0);
        if (vc == 191 && f % 2 == 0) begin while (vc != 192) @(negedge clk); repeat ($urandom_range(0, 400)) @(negedge clk); end    // the VBlank handler
        else if (r < 2) begin while (d.hc < 3211 + $urandom_range(0, 9)) @(negedge clk); end       // the clocks around the HBlank
        else if (r < 4) begin while (d.hc == 0 || !(hbl || !hbw && d.hc > 3230)) @(negedge clk); end  // around the pulse (or nothing waits)
        else repeat ($urandom_range(0, 2500)) @(negedge clk);
        cw(1);
      end
      while (d.hc >= 3200 && d.hc <= 3205) @(negedge clk);
    end
    $display("CHECK HBA=%0d: pulses %0d, %0d of them in the next line, %0d at the next HBlank; of an enabled channel %0d started it, %0d skipped (enabled since the HBlank), %0d of those line 191's in VBlank; errors %0d", HBA, npulse, nlate, nforce, nrun, nskip, nvb, errs);
    if (nlate < 100 || npulse - nlate < 100 || nforce < 5 || nrun < 300 || nskip < 100 || nvb < 1) begin $display("NOT EXERCISED"); errs++; end
    if (errs != 0) $fatal(1, "DISP_DMA_FAIL"); $display("DISP_DMA PASS"); $finish;
  end
endmodule
