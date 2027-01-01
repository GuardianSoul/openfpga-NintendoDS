// nds_l3d_xscroll LN behind the real nds_disp: engine A shows the 3D layer (BG0, priority 1) over two empty text BGs (priority 3, drawn
// before it), as Pokemon Platinum's field does, and an HBlank handler writes BG0HOFS after most HBlanks, +x and -x in turn (its grass
// encounter: pokeplatinum src/overlay005/encounter_effect.c), or the CPU writes it inside a line. The 3D line holds its own x as a color,
// so every pixel sent tells which scroll it was drawn with: it must be the one BG0HOFS held at that line's HBlank (R166: a write in the
// HBlank counts from the next line), outside the 3D line the backdrop. LN 0 and the planted bug must fail.
module tb_disp_l3x;
  import gpu2d_pkg::*;
  parameter integer FRAMES = 4, LN = 1;
  logic clk = 0, rst = 1; always #5 clk = !clk;
  logic req = 0; logic [12:2] ad = 0; logic [31:0] wd = 0; logic pwe = 0; logic [8:0] pa = 0; wire vr_req, go, pv, pe, late; blk_t blk; logic vr_rv = 0; wire [8:0] vc; wire [7:0] pl, px, ra, ra3; wire [17:0] rgb;
  int n = 0, lat = 8; logic [2:0] b = 0; wire ack = vr_req && n == 0 && b == 0;
  always @(posedge clk) begin vr_rv <= 0; if (rst) begin n <= 0; b <= 0; end else if (ack) begin n <= lat; b <= 4; end else if (n != 0) n <= n - 1; else if (b != 0) begin vr_rv <= 1; b <= b - 1; end end
  wire [31:0] rd; logic [31:0] rd3;
  always @(posedge clk) rd3 <= {8'h1F, 2'b00, 6'h3E, 2'b00, 2'b00, ra3[7:5], 1'b0, 2'b00, ra3[4:0], 1'b0};      // (the 3D line: its x in green and red)
  nds_disp #(.HBD(1), .TEX_IDXW(7), .OTEX_IDXW(8)) d (.clk, .rst, .vram_wr(1'b0), .w_v(1'b0), .w_vis(6'd0), .w_arm7(1'b0), .w_vbl(1'b0), .w_chg(1'b0), .w_view(3'd0), .vw_v(1'b0), .vw_blk(18'd0),
    .l3d_go(go), .l3d_line(), .l3d_raddr(ra), .l3d_rdata(rd), .io_req(req), .io_cpu(1'b0), .io_we(1'b1), .io_be(4'h3), .io_addr(ad), .io_wdata(wd), .io_rdata(),
    .powcnt1(16'h0207), .lcdc_ab(4'd0), .vcount(vc), .line_start(), .irq_vblank(), .irq_hblank(), .irq_vcount(), .dma_vblank(), .dma_hblank(), .dma_dstart(), .dma_dstop(), .dma_mmstop(), .frame_start(),
    .vr_req, .vr_blk(blk), .vr_word(), .vr_ack(ack), .vr_rvalid(vr_rv), .vr_rdata(64'd0),
    .cap_we(), .cap_addr(), .cap_data(), .cap_ready(1'b1), .pal_we(pwe), .oam_we(1'b0), .po_waddr(pa), .po_wdata(32'd0), .po_be(4'hF), .pal_cq(), .oam_cre(1'b0), .oam_cgnt(), .oam_cq(),
    .px_valid(pv), .px_eng(pe), .px_line(pl), .px_x(px), .px_rgb(rgb), .eng_dark(2'd0), .stat_late(late), .hurry2d(), .hurry2d_a(), .diag_d_ev(), .diag_d_bgmax(), .diag_v_start(), .diag_v_stop(), .diag_l2d_v(), .diag_l2d_line());
  nds_l3d_xscroll #(.LN(LN != 0)) xs (.clk, .rst, .rend_en(1'b1), .go, .io_req(req), .io_cpu(1'b0), .io_we(1'b1), .io_be(4'h3), .io_addr({11'd0, ad}), .io_wdata(wd), .raddr(ra), .rdata(rd), .l3d_raddr(ra3), .l3d_rdata(rd3));

  logic [8:0] xp = 0, ex [192]; int errs = 0, np = 0, nin = 0, nw = 0, nwj = 0, nlate = 0; logic on = 0, bad_l; logic [8:0] sx; logic [17:0] want;
  int badl = -1, nbl = 0;
  always @(posedge clk) if (!rst) begin
    if (req && ad == 11'h004) begin xp <= wd[8:0]; nw++; if (d.bg_busy && !d.bg_eng) nwj++; end
    if (d.t_hbl && vc < 192) ex[vc[7:0]] <= xp;
    if (late) nlate++;
    if (pv && !pe && on) begin
      sx = 9'(px) + ex[pl]; want = 18'd0; np++;                       // (inside the 3D line when 0 <= x + scroll < 256, the scroll signed)
      if (!sx[8]) begin want = {6'h3E, 2'b00, sx[7:5], 1'b0, sx[4:0], 1'b0}; nin++; end
      if (rgb !== want) begin errs++; if (int'(pl) != badl) begin badl = int'(pl); nbl++; end if (errs < 5) $display("PIXEL_MISMATCH line %0d x %0d: %h, want %h (scroll %0d)", pl, px, rgb, want, ex[pl]); end
    end
  end
  task automatic io(input logic [12:0] a, input logic [31:0] x); ad = a[12:2]; wd = x; req = 1; @(negedge clk); req = 0; endtask
  task automatic at(input int c); while (d.hc != c) @(negedge clk); endtask
  int s, r;
  initial begin
    for (int i = 0; i < 192; i++) ex[i] = 0;
    repeat (4) @(negedge clk); rst = 0; @(negedge clk);
    for (int i = 0; i < 512; i++) begin pwe = 1; pa = 9'(i); @(negedge clk); end pwe = 0;
    force d.io_be = 4'hF; io(13'h0000, 32'h0001_0708); io(13'h0008, 32'h0103_0001); io(13'h000C, 32'h0000_0203); io(13'h1000, 32'h0001_0100); io(13'h0050, 0); io(13'h006C, 0); release d.io_be;
    while (vc != 262) @(negedge clk); @(negedge clk);
    for (int f = 0; f < FRAMES; f++) begin
      at(1); on = 1; lat = f == 0 ? 2 : f == 1 ? 6 : 9;
      for (int i = 0; i < 263; i++) begin
        s = $urandom_range(0, 90); r = $urandom_range(0, 7);
        at(3216 + $urandom_range(80, 700));                            // the handler: bands of two lines, +s and -s
        if (r != 0) io(13'h0010, {23'd0, 9'(vc[1] ? s : -s)});
        if (r > 5) begin at($urandom_range(10, 3100)); io(13'h0010, 32'($urandom_range(0, 511))); end
        at(3150);
      end
    end
    $display("CHECK LN=%0d: pixels of engine A %0d (%0d inside the 3D line), scroll writes %0d, %0d of them while engine A's line was drawn, late lines %0d; wrong pixels %0d in %0d lines", LN, np, nin, nw, nwj, nlate, errs, nbl);
    if (np < 256 * 192 * (FRAMES - 1) || nin < np / 2 || nin == np || nwj < 200 || nlate != 0) begin $display("NOT EXERCISED"); errs++; end
    if (errs != 0) $fatal(1, "DISP_L3X_FAIL"); $display("DISP_L3X PASS"); $finish;
  end
endmodule
