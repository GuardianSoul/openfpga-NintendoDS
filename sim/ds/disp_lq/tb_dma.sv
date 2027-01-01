// The HBlank DMA with the 2D line queue: the real nds_disp (LQ) and sys_dma (LQ, HBM, HBN) on a VRAM of changing speed, so that lines are drawn up to
// about two lines behind. Four HBlank channels a picture, of random kinds (into palette/VRAM/OAM, registers or main RAM; from main RAM or VRAM), enabled in
// the vertical blank, often while the last lines are still to be drawn; now and then an immediate DMA on channel 0. The rules:
//  A  a channel into palette, VRAM or OAM, or out of VRAM, starts after its line's jobs (BG of the line, OBJ of the next), and no job starts while it works,
//     unless that line would miss its time (nds_disp lq_dw)
//  B  one into a register starts in its own line, after the line's registers were taken; one into main RAM at the HBlank, but behind a lower one with the late pulse
//  C  each runs once a line, 192 times a picture, and never before line 0 when it was enabled in the vertical blank. (Not judged where a line's
//     pulse couldn't wait for the channels of the one before, because two more lines waited)
//  D  the 2D engine is not held by a channel that itself waits for a lower one, nor by an immediate DMA into VRAM
// In every second picture an interrupt handler switches channels off and on in the lines, of any kind, with repeat or once, some of them again on every line. There
//  E  a channel with repeat starts once for each HBlank at which it was on, one without it once, whatever becomes of the channels before it. (One that was on at an
//     HBlank whose late start is still to come may take that one after it is set anew: a line early, as without the queue)
module tb_lq_dma;
  import gpu2d_pkg::*;
  parameter integer FRAMES = 40;
  parameter bit LQO = 0, LQL = 0, LQH = 0;
  logic clk = 0, rst = 1; always #5 clk = !clk;
  logic req = 0; logic [12:2] ad = 0; logic [31:0] wd = 0; wire vr_req, hbl, hbm, hbw, hbn, m_run, m_pend; blk_t blk; logic vr_rv = 0; wire [8:0] vc;
  int n = 0, lat = 8; logic [2:0] b = 0; wire ack = vr_req && n == 0 && b == 0;
  always @(posedge clk) begin vr_rv <= 0; if (rst) begin n <= 0; b <= 0; end else if (ack) begin n <= lat; b <= 4; end else if (n != 0) n <= n - 1; else if (b != 0) begin vr_rv <= 1; b <= b - 1; end end
  nds_disp #(.LQ(1), .LQO(LQO), .LQL(LQL), .LQH(LQH), .X230(1), .LBX(1), .OMQ(1), .PRQ(1), .RPR(1), .WYR(1), .LNC(1), .SWR(1), .WXR(1), .PALH(2'b11), .GLF(1), .RMP(1), .ORW(1), .OBW(1), .HBD(1), .VCM(1), .HBE(1), .OAM_CPU(1),
      .TAG_MLAB(1), .HURRY_AT(1), .CBD(1), .SZR(1), .CBQ(1), .PFN(1), .WH_RAM(1), .WYZ(1), .PRD(1), .RDZ(1), .TEX_IDXW(8), .OTEX_IDXW(8), .OPFT(1), .CFL(1), .THASH(5), .EHASH(1), .WSPLIT(3), .VRL(16)) d (.clk, .rst,
    .vram_wr(1'b0), .w_v(1'b0), .w_vis(6'd0), .w_arm7(1'b0), .w_vbl(1'b0), .w_chg(1'b0), .w_view(3'd0), .w_pg(6'd0), .vw_v(1'b0), .vw_blk(18'd0),
    .x230(1'b0), .x3d(9'd0), .l3d_x(), .l3d_next(1'b1), .l3d_go(), .l3d_line(), .l3d_raddr(), .l3d_rdata(32'd0), .io_req(req), .io_cpu(1'b0), .io_we(1'b1), .io_be(4'hF), .io_addr(ad), .io_wdata(wd), .io_rdata(),
    .powcnt1(16'h0203), .lcdc_ab(4'd0), .ff_jump(1'b0), .ff_hold(1'b0), .ff_skip(1'b0), .ff_on(1'b0), .ff_ev(), .ff_idle(), .ff_cap(), .vcount(vc), .line_start(), .vs_act(), .vs_dc(), .irq_vblank(), .irq_hblank(), .irq_vcount(),
    .dma_vblank(), .dma_hblank(hbl), .dma_hblank_m(hbm), .dma_m_run(m_run), .dma_m_pend(m_pend), .vwb_busy(1'b0), .dma_hb_now(hbn), .dma_hb_wait(hbw), .dma_dstart(), .dma_dstop(), .dma_mmstop(), .frame_start(),
    .vr_req, .vr_blk(blk), .vr_word(), .vr_ack(ack), .vr_rvalid(vr_rv), .vr_rdata(64'h0011_0022_0033_0044 + {4{16'(blk)}}),
    .cap_we(), .cap_addr(), .cap_data(), .cap_ready(1'b1), .pal_we(1'b0), .oam_we(1'b0), .po_waddr(9'd0), .po_wdata(32'd0), .po_be(4'd0), .pal_cq(), .oam_cre(1'b0), .oam_cgnt(), .oam_cq(), .oam_cw(), .oam_chs(),
    .px_valid(), .px_eng(), .px_line(), .px_x(), .px_rgb(), .swap(1'b0), .px_swap(), .px_full(1'b0), .eng_dark(2'd0), .stat_late(), .hurry2d(), .hurry2d_a(),
    .diag_d_ev(), .diag_d_bgmax(), .diag_v_start(), .diag_v_stop(), .diag_l2d_v(), .diag_l2d_line());
  logic cnt_we = 0; logic [1:0] ch = 0; logic [31:0] cnt = 0; wire [7:0] en_q, dbg; wire m_req; logic m_ack = 0; wire [4:0] ra; logic [63:0] rf [32]; logic [63:0] reg_rd; always @(posedge clk) reg_rd <= rf[ra];
  sys_dma #(.FAST(1), .FILL1(1), .UALL(1), .PAIR(1), .RDL(1), .RST(1), .CLR(1), .NXT(1), .P7F(1), .HBN(1), .HBM(1), .LQ(1)) dma (.clk, .rst, .cnt_we, .cpu(1'b0), .ch, .be(4'hF), .wdata(cnt), .en_q, .reg_gnt(1'b1),
    .reg_raddr(ra), .reg_rd, .trig9({5'd0, hbl, 1'b0}), .hb_wait(hbw), .trig9_hbm(hbm), .trig9_now(hbn), .m_run, .m_pend, .prio7(1'b0), .gx_low(1'b0), .stop9(7'd0), .trig7(3'd0), .m_req, .m_we(), .m_cpu(), .m_size32(), .m_addr(),
    .m_src(), .m_unit(), .m_dst(), .m_sfix(), .m_dfix(), .m_pair(), .m_ln(), .m_more(), .m_wdata(), .m_ack, .m_rdata(32'd0), .busy(), .hb_run(), .irq9(), .irq7(), .dbg_run(dbg), .lat_lost());
  integer BUSY = 4; int mg = 0; always @(posedge clk) begin m_ack <= 0; if (rst || m_ack) mg <= 0; else if (m_req && mg < BUSY) mg <= mg + 1; else if (m_req) m_ack <= 1; end

  // ---- the rules
  typedef enum {LATE, REGS, MAIN, NOW} kind_t;
  kind_t kd [4]; bit act [4]; bit vsrc [4];        // each channel's kind, enabled for the next picture, reads VRAM
  int errs = 0, runs [4], dl = -1, nl = 0, nr = 0, nm = 0, nm_b = 0, nd = 0, ndw = 0, nesc = 0, idle_d = 0, behind = 0, nv = 0, npend = 0, nearly = 0, idle_c = 0, nheld = 0, ngave = 0; logic [7:0] dq = 0; bit fresh [4], gave = 0;       // fresh: set in this blank
  bit rep [4], hn = 0, evl = 0; int owed [4], spare [4]; bit ow1 [4]; int nlong = 0, nbusy = 0, late_end = 0, tr = 0, nhe = 0, nhs = 0, nea = 0, np1 = 0, ns1 = 0, since_ev = 100000;          // the handler's: with repeat; HBlanks a channel still owes a start for; those it may take; a handler's picture
  int ph = 0, nly = 0; bit first [4];                    // late pulses still to come; those that may start a channel enabled since
  bit [3:0] now9 = 0; int since_now = 0; bit loaded = 0; logic [4:0] pm = 0; logic [1:0] ps = 0;
  task automatic bad(input string s); errs++; if (errs < 12) $display("%s: line %0d clock %0d (channels run %b, queue %0d, its line %0d)", s, vc, d.hc, dbg[3:0], d.lq_n, d.lq_l); endtask
  always @(posedge clk) if (!rst) begin
    dq <= dbg;
    if (d.t_hbl && dbg[0] && kd[0] == NOW && |dbg[3:1]) begin gave <= 1; nlong++; end      // (behind a long immediate DMA a channel still waits at the next HBlank: that start is lost, on the DS as well)
    if (d.t_hbl) begin loaded <= 0; since_now <= 0; for (int i = 0; i < 4; i++) ow1[i] = owed[i] != 0; if (vc < 192) for (int i = 0; i < 4; i++) if (act[i] && kd[i] != NOW) begin
      if (kd[i] == MAIN && dbg[i] && !owed[i] && !lower(i)) nbusy++;                       // (one that still works, with no lower one to wait for: a start is ignored, as on the DS)
      else if (rep[i] || owed[i] == 0) owed[i]++; if (first[i] && rep[i] && kd[i] == LATE && ph > 0) begin spare[i] += ph; nly += ph; end first[i] = 0; end end else since_now <= since_now + 1;
    if (d.t_hbl && vc < 192) ph <= ph + 1 - int'(hbm); else if (hbm && ph != 0) ph <= ph - 1; else if (vc == 200 && d.lq_ld) ph <= 0;
    if (hbl) loaded <= 1;
    if (d.lq_end && m_pend) begin gave <= 1; ngave++; end
    if (hbm) begin dl <= int'(d.lq_l) - (d.lq_ld ? 0 : 1); if (d.lq_n != 0) behind++; end
    pm <= {pm[3:0], hbm}; ps <= {ps[0], hbl};
    since_ev <= since_ev + 1;
    if (tr) begin                                                         // (+tr=1: a trace)
      if (hbn) $display("T %0d.%0d HBlank: on %b new %b owes %b runs %b", vc, d.hc, dma.en[3:0], dma.hb_new, dma.hbn_w, dma.run[3:0]);
      if (hbm) $display("T %0d.%0d late pulse, on %b new %b owes %b runs %b", vc, d.hc, dma.en[3:0], dma.hb_new, dma.hbn_w, dma.run[3:0]);
      if (cnt_we) $display("T %0d.%0d CNT %0d = %08x kind %0d", vc, d.hc, ch, cnt, kd[ch]);
      for (int i = 0; i < 4; i++) if (dbg[i] && !dq[i]) $display("T %0d.%0d start %0d, owed %0d spare %0d", vc, d.hc, i, owed[i], spare[i]);
    end
    for (int i = 0; i < 4; i++) if (dbg[i] && !dq[i]) begin           // a start
      runs[i]++;
      if (act[i] && kd[i] != NOW) begin
        if (hn) nhs++;
        if (owed[i] != 0) owed[i]--; else if (spare[i] != 0 || !rep[i] && kd[i] == LATE && !fresh[i]) begin nea++; if (spare[i] != 0) spare[i]--; end
        else if (!fresh[i]) bad($sformatf("E: channel %0d (kind %0d) starts without an HBlank", i, kd[i]));
        if (!rep[i]) begin act[i] = 0; owed[i] = 0; end
      end
      if (fresh[i]) begin nearly++; bad($sformatf("C: channel %0d starts in the vertical blank", i)); end
      case (kd[i])
        LATE: begin nl++; if (d.bg_busy || d.obj_busy || d.bg_start || d.obj_start || !(|pm[1:0])) bad($sformatf("A: channel %0d starts beside a job, or not behind one", i)); if (vsrc[i]) nv++; end
        REGS: begin nr++; if (!loaded || since_now > 1000) bad($sformatf("B: channel %0d (registers) starts too early or late", i)); end
        MAIN: begin nm++; lower_late(i); end
        default: ;
      endcase
    end
    // a job starts beside a DMA of the late kind that really works
    if (d.lq_go) begin
      int w; w = -1; for (int i = 3; i >= 0; i--) if (dbg[i]) w = i;
      if (w >= 0 && kd[w] == LATE) begin if (d.lq_n == 7 || d.lq_n == 2 && !d.dstat[0][1] && d.hc[11]) nesc++; else bad($sformatf("A: a line starts while channel %0d works", w)); end
    end
    // D: something waits in the queue and nothing holds it
    begin
      int w; w = -1; for (int i = 3; i >= 0; i--) if (dbg[i]) w = i;
      if (!d.lq_on && !d.lq_ld && !(w >= 0 && kd[w] == LATE)) idle_c++; else idle_c = 0;
      if (w >= 0 && kd[w] != LATE && !d.lq_on && !d.lq_ld && (dbg[1] && kd[1] == LATE || dbg[2] && kd[2] == LATE || dbg[3] && kd[3] == LATE)) nheld++;
      if (idle_c == 40) bad("D: the queue stands still");
      w = 0; for (int i = 0; i < 4; i++) if (dbg[i] && (kd[i] == LATE || kd[i] == MAIN)) w = 1;
      if (d.lq_on && d.jobs_left == 0 && d.ojobs_left == 0 && !d.bg_busy && !d.bg_start && !d.obj_busy && !d.obj_start && w == 0) idle_d++; else idle_d = 0;
      if (idle_d == 40) bad("D: a line that is done doesn't end");
    end
  end
  task automatic lower_late(input int i);
    bit l; l = 0; for (int j = 0; j < i; j++) if (act[j] && kd[j] == LATE) l = 1;
    if (since_ev < 9000 || hn && (|pm[1:0])) return;                   // (the handler has changed the order's reason, or the lower one ran once)
    if (l) begin nm_b++; if (!(|pm[1:0]) && !(since_now < 4 && ow1[i])) bad($sformatf("B: channel %0d (main RAM) starts before a lower one's line is drawn", i)); end
    else if (lower_regs(i)) begin if (!(|pm[1:0]) && !(since_now < 4 && ow1[i])) bad($sformatf("B: channel %0d (main RAM) starts not with the late pulse", i)); end
    else if (since_now > 8) bad($sformatf("B: channel %0d (main RAM) starts %0d clocks after the HBlank", i, since_now));
  endtask
  function automatic bit lower(input int i); lower = 0; for (int j = 0; j < i; j++) if ((act[j] || dbg[j]) && (kd[j] == REGS || kd[j] == LATE)) lower = 1; endfunction
  function automatic bit lower_regs(input int i); lower_regs = 0; for (int j = 0; j < i; j++) if (act[j] && kd[j] == REGS) lower_regs = 1; endfunction
  int lt = 0; integer SLOW = 60;
  always @(posedge clk) if (lt == 0) begin lt <= $urandom_range(300, 6000); lat <= $urandom_range(0, 9) < 6 ? $urandom_range(0, 10) : $urandom_range(10, SLOW); end
    else if (late_end != 0 && vc >= 189 && vc < 192) begin lat <= 45; lt <= 300; end                 // (every second picture: its last lines are late)
    else lt <= lt - 1;
  task automatic io(input logic [12:0] a, input logic [31:0] x); ad = a[12:2]; wd = x; req = 1; @(negedge clk); req = 0; endtask
  task automatic cntw(input int c, input logic [31:0] x); rf[{3'b001, 2'(c)}] = {32'd0, x}; cnt_we = 1; ch = 2'(c); cnt = x; @(negedge clk); cnt_we = 0; repeat (4) @(negedge clk); endtask
  task automatic setup(input int c);
    logic [3:0] dr, sr; int r; r = $urandom_range(0, 9);
    cntw(c, 32'd0); while (dbg[c]) @(negedge clk);
    fresh[c] = 1;
    owed[c] = 0; spare[c] = 0;
    if (r == 0) begin act[c] = 0; return; end
    act[c] = 1; sr = $urandom_range(0, 3) == 0 ? 4'd6 : 4'd2; dr = r < 5 ? 4'(5 + $urandom_range(0, 2)) : r < 7 ? 4'd4 : 4'd2;
    kd[c] = dr >= 5 || sr == 6 ? LATE : dr == 4 ? REGS : MAIN; vsrc[c] = sr == 6;
    rf[{3'b000, 2'(c)}] = {4'd0, dr, 24'h000400, 4'd0, sr, 24'h002000};
    if (hbw) npend++;
    rep[c] = 1; owed[c] = 0; spare[c] = 0; first[c] = 0;
    cntw(c, {1'b1, 1'b0, 3'd2, 1'b1, 1'b1, 2'b00, 2'b00, 21'($urandom_range(1, 60))});
  endtask
  // the handler sets a channel anew: k 0 off, 1 with repeat, 2 once
  task automatic anew(input int c, input int k, input bit same);
    logic [3:0] dr, sr; int r, o; bit was; r = $urandom_range(0, 9);
    was = act[c] && kd[c] == LATE; o = owed[c] + spare[c]; act[c] = 0; owed[c] = 0; spare[c] = 0; nhe++; since_ev = 0;
    cntw(c, 32'd0); while (dbg[c]) @(negedge clk);
    if (k == 0) return;
    if (!same) begin
      sr = $urandom_range(0, 3) == 0 ? 4'd6 : 4'd2; dr = r < 5 ? 4'(5 + $urandom_range(0, 2)) : r < 7 ? 4'd4 : 4'd2;
      kd[c] = dr >= 5 || sr == 6 ? LATE : dr == 4 ? REGS : MAIN; vsrc[c] = sr == 6; rf[{3'b000, 2'(c)}] = {4'd0, dr, 24'h000400, 4'd0, sr, 24'h002000};
    end
    rep[c] = k == 1; first[c] = 1; spare[c] = was && kd[c] == LATE ? o : 0; act[c] = 1;
    cntw(c, {1'b1, 1'b0, 3'd2, 1'b1, k == 1, 2'b00, 2'b00, 21'($urandom_range(1, 60))});
  endtask
  initial begin
    void'($value$plusargs("tr=%d", tr)); void'($value$plusargs("slow=%d", SLOW)); void'($value$plusargs("busy=%d", BUSY));
    for (int i = 0; i < 32; i++) rf[i] = 0; for (int i = 0; i < 4; i++) begin act[i] = 0; kd[i] = NOW; runs[i] = 0; vsrc[i] = 0; fresh[i] = 0; rep[i] = 0; owed[i] = 0; spare[i] = 0; end
    repeat (4) @(negedge clk); rst = 0; repeat (100) @(negedge clk);
    for (int g = 0; g < 2; g++) begin io({g[0], 12'h000}, g == 1 ? 32'h0001_1300 : 32'h0001_1F00); io({g[0], 12'h008}, 32'h0104_0000); io({g[0], 12'h00C}, 32'h030C_0208); end
    for (int f = 0; f < FRAMES; f++) begin
      while (vc != 192) @(negedge clk);
      if (late_end != 0) repeat ($urandom_range(20, 1500)) @(negedge clk);                     // (its last lines are still to be drawn)
      else if ($urandom_range(0, 2) == 0) while (vc != 200) @(negedge clk); else repeat ($urandom_range(20, 5000)) @(negedge clk);
      if (f != 0) begin
        // (what is still to run for the last lines runs with the old settings: wait for it where a channel is set anew only now and then)
        if (late_end == 0 && $urandom_range(0, 1)) while (hbw || |dbg[3:0] || hbm || |pm) @(negedge clk);
      end
      if (hbw) ndw++;
      begin bit whole; whole = !hbw && dbg[3:0] == 0 && !hbm && !(|pm); for (int i = 0; i < 4; i++) if (f != 0 && act[i] && whole && !hn && runs[i] != 192 && !gave) bad($sformatf("C: channel %0d (kind %0d) ran %0d times", i, kd[i], runs[i])); if (whole) nd++; end
      hn = f % 2 == 1; late_end = f / 2 % 2;
      for (int i = 3; i >= 0; i--) setup(i);
      while (vc != 0) @(negedge clk);
      gave = 0; for (int i = 0; i < 4; i++) begin runs[i] = 0; fresh[i] = 0; end
      // an immediate DMA on channel 0 in the picture, when it has no other work: a long one, in front of the others
      if (hn) while (vc < 188) begin
        int c, k, m; c = $urandom_range(0, 3); k = $urandom_range(0, 2); m = $urandom_range(0, 3);
        repeat ($urandom_range(1, 9)) begin while (d.hc != 3000) @(negedge clk); @(negedge clk); end
        // (behind an HBlank, some of them behind the line's late pulse, or in the next line)
        begin
          int d0, r0, nn; d0 = $urandom_range(90, m == 1 ? 3600 : 700); nn = k == 2 && m == 0 ? 12 : 1; r0 = runs[c];
          for (int q = 0; q < nn; q++) begin
            while (since_now > 20) @(negedge clk); repeat (d0) @(negedge clk); anew(c, k, q != 0);
            if (nn > 1) while (since_now < 3700 && d.hc != 3000) @(negedge clk);
          end
          if (nn > 1 && kd[c] == LATE) begin np1 += nn - 1; ns1 += runs[c] - r0; end           // (set again on every line: nearly every time it has run before)
        end
        // what every channel still owed at the last HBlanks was started, once the queue has drawn everything and nothing works
        while (!(d.lq_ld && !hbm && !(|pm) && dbg[3:0] == 0 && since_now > 400 && since_now < 3900)) @(negedge clk);
        for (int i = 0; i < 4; i++) if (act[i] && owed[i] != 0 && !gave) bad($sformatf("E: channel %0d (kind %0d) has not started for %0d HBlanks", i, kd[i], owed[i]));
        for (int i = 0; i < 4; i++) begin owed[i] = 0; spare[i] = 0; end gave = 0;
      end
      else if (!act[0]) repeat (6) begin
        repeat ($urandom_range(1, 20)) begin while (d.hc != 2000) @(negedge clk); @(negedge clk); end
        repeat ($urandom_range(0, 1) * $urandom_range(0, 4000)) @(negedge clk);
        kd[0] = NOW; rf[5'b00000] = {$urandom_range(0, 1) ? 32'h0600_0400 : 32'h0200_0400, 32'h0200_2000}; cntw(0, 32'h8400_0000 | 32'($urandom_range(100, f % 8 == 0 ? 700 : 250)));
      end
    end
    $display("CHECK handler: %0d channels set anew, %0d starts in those pictures, %0d of them by the late pulse of an HBlank before; set again on %0d lines: %0d starts; %0d lines late as one was enabled", nhe, nhs, nea, np1, ns1, nly);
    if (ns1 * 10 < np1 * 9) begin errs++; $display("E: a channel set again on every line starts only %0d of %0d times", ns1, np1); end
    $display("CHECK starts: %0d late (%0d out of VRAM; %0d pulses while the queue held more), %0d registers, %0d main RAM (%0d behind a lower one); %0d channels set while a pulse was to come, %0d pictures so; %0d pictures counted, %0d pulses couldn't wait, %0d channels behind a long one, %0d still at work; %0d escapes; %0d clocks held by another; errors %0d",
             nl, nv, behind, nr, nm, nm_b, npend, ndw, nd, ngave, nlong, nbusy, nesc, nheld, errs);
    if (nl < 500 || nv < 200 || behind < 200 || nr < 200 || nm < 200 || nm_b < 100 || npend < 5 || nd < 5 || nhe < 200 || nhs < 2000) begin $display("NOT EXERCISED"); errs++; end
    if (errs != 0) $fatal(1, "LQ_DMA_FAIL"); $display("LQ_DMA PASS"); $finish;
  end
endmodule
