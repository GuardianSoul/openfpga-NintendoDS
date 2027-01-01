// sim/ds/swap_sweep: the whole 3D unit (GX front, engine, polygon store, raster, line ring) with the card's parameters and a display,
// SWAP_BUFFERS at every phase of the frame. Each list's picture is one hash; a frame shown must be, on all 192 lines, the picture of
// the list the last VBlank took (or, a late swap, of one of the two lists before it: counted).
//   +ref=FILE +mkref=1   every list alone with time to spare: its picture's hash into FILE. Without mkref: the sweep against FILE
//   +n=N lists  +seed=S (the lists; the same in both runs)  +t=S (the sweep's times)  +rend=1 (rendering or the engine switched off
//   and on at random; 2: off for up to several frames)  +clip=N (each list ends in 60 polygons that cross the view's edge and its swap, sent
//   N clocks before the VBlank or up to 8,000 later; a file of its own for +ref)  +zero=1 (no pauses: swaps as close together as the front lets them)
`timescale 1ns/1ps
module tb_swap_sweep;
  import gpu2d_pkg::*;
  parameter integer PSW = 1;
  parameter integer LC = 2130;                                            // clocks a line (4,260 on the core)
  logic clk = 0, clk_2x = 0, rst = 1, tick = 0;
  always #3.75 clk_2x = !clk_2x;
  always @(posedge clk_2x) clk = !clk;
  always_ff @(posedge clk) tick <= !rst && !tick;
  logic [6:0] ss_gxpage = 0; logic geom_en = 1, rend_en = 1, vblank, line215, sw_close, sw_lim; logic [15:0] disp3dcnt = 16'h0008;
  logic io_req = 0, io_cr = 0, io_we = 1; logic [3:0] io_be = 4'hF; logic [11:2] io_addr = 0; logic [31:0] io_wdata = 0; logic io_ack; logic [31:0] io_rdata;
  logic dx_valid = 0, dx_ready, dx_idle, irq_gxfifo, dma_gx_low, ovf_set, udf_set;
  logic p_req, p_we, p_urg, p_n8, p_w4, p_wnext, p_ack = 0, p_rvalid = 0; logic [22:2] p_addr; logic [31:0] p_wdata, p_rdata = 0;
  logic vram_wr = 0, t_req, t_half, t_ack = 0, t_rvalid = 0; blk_t t_blk; logic [1:0] t_word; logic [63:0] t_rdata = 0;
  logic l3d_go = 0; logic [7:0] l3d_line = 0, l3d_raddr = 0; logic [31:0] l3d_rdata;
  logic rg_wreq, rg_wlast, rg_wack, wfree = 0, rg_rreq, rg_hurry, rg_rack = 0, rg_rvalid = 0, rg_wdrained = 1; logic [23:0] rg_waddr, rg_raddr;
  logic [31:0] rg_wdata, rg_rdata = 0; logic [8:0] rg_wfill = 0, rg_wpcnt = 0;
  logic [7:0] diag_g_ev; logic [31:0] diag_g_val, diag_r_val; logic ev_swtake, ev_swdone, ev_frgo; logic [15:0] diag_g_used;
  logic diag_s_start, diag_s_stop, diag_t_start, diag_t_stop, diag_l3d_v; logic [10:0] diag_r_ev; logic [8:0] diag_l3d_line;
  `include "inst.svh"

  int unsigned jr = 32'h9E3779B9; function automatic int unsigned jrnd(input int unsigned m); jr = jr * 1664525 + 1013904223; return (jr >> 8) % m; endfunction
  // the store's PSRAM behind nds_mr_arb: a word write; a block write (a word a clock on p_wnext, the ack after the last); 4 or 8 words read
  logic [31:0] mem [1 << 21]; int ps = 0, pc = 0, pk = 0, pn = 0; logic [22:2] pa;
  assign p_wnext = ps == 2;
  always_ff @(posedge clk) begin
    p_ack <= 0; p_rvalid <= 0;
    case (ps)
      0: if (p_req && !p_ack) begin
           pn <= p_we ? (p_n8 ? (p_w4 ? 4 : 8) : 1) : p_n8 ? 8 : 4; pk <= 0; pc <= 4 + int'(jrnd(14));
           pa <= p_we ? (p_n8 ? {p_addr[22:5], p_w4 & p_addr[4], 2'b00} : p_addr) : p_n8 ? {p_addr[22:5], 3'd0} : {p_addr[22:4], 2'd0};
           ps <= p_we ? (p_n8 ? 2 : 3) : 1; if (!p_we) p_ack <= 1;
         end
      1: if (pc != 0) pc <= pc - 1; else begin p_rvalid <= 1; p_rdata <= mem[pa + 21'(pk)]; pk <= pk + 1; if (pk + 1 == pn) ps <= 0; end
      2: begin mem[pa + 21'(pk)] <= p_wdata; pk <= pk + 1; if (pk + 1 == pn) begin p_ack <= 1; ps <= 4; end end
      3: begin mem[pa] <= p_wdata; p_ack <= 1; ps <= 4; end
      default: if (pc != 0) pc <= pc - 1; else ps <= 0;                   // (the chip still writes)
    endcase
  end
  // the ring's SDRAM (as tb_ds)
  logic [31:0] rgm [int]; int rs = 0, rc = 0, rk = 0, ra = 0;
  assign rg_wack = rg_wreq && wfree;
  always_ff @(posedge clk) begin
    rg_rack <= 0; rg_rvalid <= 0;
    if (rg_wreq && rg_wack) rgm[int'(rg_waddr)] = rg_wdata;
    wfree <= jrnd(4) != 0;
    case (rs)
      0: if (rg_rreq && !rg_rack) begin rs <= 1; rc <= 12; ra <= int'(rg_raddr); end
      1: if (rc != 0) rc <= rc - 1; else begin rg_rack <= 1; rs <= 2; rk <= 0; rc <= 6; end
      default: if (rc != 0) rc <= rc - 1; else begin rg_rvalid <= 1; rg_rdata <= rgm.exists(ra + rk) ? rgm[ra + rk] : 32'hDEADBEEF; rk <= rk + 1; if (rk == 7) rs <= 0; end
    endcase
  end
  // no textures: a request would be a fault of the bench
  always_ff @(posedge clk) if (!rst && t_req) begin $display("SWEEP a texture request"); $finish; end

  // ---- the display
  int cyc = 0, hx = 0, vy = 180; logic go = 0;
  always_ff @(posedge clk) if (!rst) begin cyc <= cyc + 1; if (hx == LC - 1) begin hx <= 0; vy <= vy == 262 ? 0 : vy + 1; end else hx <= hx + 1; end
  assign vblank = !rst && hx == 0 && vy == 192, line215 = !rst && hx == 0 && vy == 215, sw_close = !rst && hx == 0 && vy == 230, sw_lim = !rst && hx == 0 && vy == 237;
  logic [63:0] h = 0; int id = 0, fr = 0; bit offs = 0; bit dbg = 0; int early = 0;
  int unsigned refh_hi [int]; logic [63:0] refh [int];
  int nfr = 0, nlate = 0, nbad = 0, nskip = 0, phase_n [12]; initial foreach (phase_n[i]) phase_n[i] = 0;
  bit mk = 0; int id1 = 0, id2 = 0;                                       // the lists the VBlanks before took
  // every output of the unit, every clock, in one number: two versions with the same number behave the same
  logic [63:0] sig = 1;
  always_ff @(posedge clk) if (!rst) sig <= {sig[62:0], sig[63] ^ sig[62] ^ sig[60] ^ sig[59]} ^ {io_ack, dx_ready, dx_idle, irq_gxfifo, dma_gx_low, p_req, p_we, p_n8, p_w4, rg_wreq, rg_rreq, rg_hurry, ev_swtake, ev_swdone, ev_frgo, l3d_rdata}
                                          ^ 64'(p_addr) * 64'd40503 ^ 64'(p_wdata) << 9 ^ 64'(rg_waddr) << 17 ^ 64'(rg_raddr) << 31 ^ 64'(rg_wdata) << 21 ^ 64'(io_rdata) << 3;
  // the lines: hashes of the reference's, late lines by number; ids: the list of the last frame that started
  logic [31:0] lh [192], rl [int]; int nl_late = 0, ids = 0, nrep = 0, nrepbad = 0, ndl; bit began = 0, offd = 0; string sl;
  always_ff @(posedge clk) begin
    if (vy < 192) begin if (hx == 1) lh[vy] <= 32'hFFFFFFFF; else if (hx >= 42 && hx < 298) lh[vy] <= {lh[vy][30:0], lh[vy][31] ^ lh[vy][21] ^ lh[vy][1] ^ lh[vy][0]} ^ {9'd0, l3d_rdata[22:0]}; end
    if (!rst && u.lv_go && (u.lv_late || u.lv_under)) begin nl_late++; if (nl_late < 40) $display("SWEEP frame %0d: line %0d is late (%s), %s", fr, u.l3d_line, u.lv_late ? "not drawn" : "not fetched", began ? "a new frame" : "a frame shown again"); end
    if (u.frame_go) begin ids <= id; began <= 1; end
    if (vy == 214 && hx == 0) begin began <= 0; offd <= 0; end
    else if (!geom_en || !rend_en) offd <= 1;                             // (as offs, with the lines before 215)
  end
  int idf = 0;                                                            // ... and the one the frame on show could have last
  always_ff @(posedge clk) begin
    l3d_go <= !rst && hx == 0 && vy < 192; if (l3d_go) l3d_line <= 8'(vy);
    l3d_raddr <= 8'(hx - 40);
    if (hx >= 42 && hx < 298 && vy < 192) h <= {h[62:0], h[63] ^ h[62] ^ h[60] ^ h[59]} ^ {33'd0, l3d_rdata[22:0]} ^ {h[7:0], 56'd0};
    if (!rst && (!geom_en || !rend_en)) offs <= 1;
    if (ev_swtake) id <= id + 1;
    if (vy == 215 && hx == 0) begin idf <= id; id1 <= idf; id2 <= id1; offs <= !geom_en || !rend_en; end
    if (vy == 192 && hx == 1) begin
      fr <= fr + 1; h <= 0;
      if (mk) begin refh[idf] = h; foreach (lh[y]) rl[idf * 256 + y] = lh[y]; end
      // a frame shown again, the engine off or not: the picture of the last frame that started
      if (!mk && !began && ids >= 3) begin nrep++; ndl = 0; sl = ""; foreach (lh[y]) if (lh[y] != rl[ids * 256 + y]) begin ndl++; if (ndl < 9) sl = {sl, $sformatf(" %0d", y)}; end
        if (ndl != 0) begin nrepbad++; if (nrepbad < 30) $display("SWEEP frame %0d, shown again%s: %0d lines are not list %0d's:%s", fr, offd ? " (engine off in between)" : "", ndl, ids, sl); end end
      else if (offs || idf < 3) nskip <= nskip + 1;
      else begin
        nfr <= nfr + 1;
        if (h == refh[idf]) begin end
        else if (h == refh[id1] || h == refh[id2]) nlate <= nlate + 1;
        else begin nbad <= nbad + 1; ndl = 0; sl = ""; foreach (lh[y]) if (lh[y] != rl[idf * 256 + y] && lh[y] != rl[id1 * 256 + y]) begin ndl++; if (ndl < 9) sl = {sl, $sformatf(" %0d", y)}; end
          if (nbad < 12) $display("SWEEP frame %0d: %0d lines are neither list's:%s", fr, ndl, sl); if (nbad < 12) $display("SWEEP frame %0d: not the picture of list %0d, %0d or %0d", fr, idf, id1, id2); end
      end
    end
  end
  // when the store's order table is written: by the line, and whether the frame shown is still needed
  // the front hands a swap to the engine once the DS model has executed it (5 clocks later): the engine is never at a swap that is not pending or taken
  int nahead = 0; bit atw_q = 0;
  wire atw = u.u_geom.u_eng.a_nx == u.u_geom.u_eng.NX_JNC && u.u_geom.u_eng.a_cond == u.u_geom.u_eng.C_SWAPGO;
  always_ff @(posedge clk) begin
    atw_q <= atw;
    if (!rst && atw && !atw_q && !u.sw_busy && !u.g_flush) begin nahead++; $display("SWEEP the engine is at a swap the DS model has not executed"); end
  end
  always_ff @(posedge clk) if (!rst && u.so_we && u.so_pos == 0) phase_n[vy < 192 ? vy / 32 : vy < 215 ? 6 : vy < 230 ? 7 : 8]++;

  // ---- the lists
  int unsigned r = 1; function automatic int unsigned rnd(input int unsigned m); r = r * 1664525 + 1013904223; return (r >> 8) % m; endfunction
  int unsigned q = 1; function automatic int unsigned qnd(input int unsigned m); q = q * 1664525 + 1013904223; return (q >> 8) % m; endfunction
  int lastw = 0;
  task automatic wr(input logic [11:0] a, input logic [31:0] d);
    clk1(); io_req <= 1; io_cr <= a[11:5] == 7'b0011010; io_addr <= a[11:2]; io_wdata <= d; @(posedge clk); io_req <= 0; io_cr <= 0;
    @(posedge clk); while (!io_ack) @(posedge clk);
    lastw = cyc;
  endtask
  task automatic cmd(input logic [7:0] c, input logic [31:0] d); wr(12'h400 + {2'b00, c, 2'b00}, d); endtask
  function automatic logic [15:0] crd(input int p); return 16'(p * 32); endfunction   // -128..127 -> -1.0..1.0 in 4.12
  task automatic list(input int k);
    automatic int nm = int'(rnd(2));
    for (int i = 0; i < k; i++) begin
      automatic int x = int'(rnd(220)) - 110, y = int'(rnd(240)) - 120, w = 4 + int'(rnd(40)), hh = 2 + int'(rnd(rnd(5) == 0 ? 160 : 30)), z = int'(rnd(200)) - 100;
      cmd(8'h29, 32'h0000_00C0 | (rnd(4) == 0 ? 32'(4 + rnd(24)) : 32'd31) << 16 | 32'(rnd(60)) << 24);
      cmd(8'h20, rnd(32768)); cmd(8'h40, 0);
      wr(12'h48C, {crd(y), crd(x)}); wr(12'h48C, 32'(crd(z)));
      wr(12'h48C, {crd(y + hh), crd(x + w)}); wr(12'h48C, 32'(crd(z)));
      wr(12'h48C, {crd(y + hh / 2), crd(x - w)}); wr(12'h48C, 32'(crd(z + 5)));
    end
    if (nm != 0) lnm = 1; else lnm = 0;
  endtask
  int lnm;
  int nl = 60, sd = 1, ts = 1, rn = 0, zr = 0, cl = 0, fd, k, d; string rf; logic [63:0] hv;
  // +rend: rendering off and on at any time; the engine off and on by the program (between two commands), often across a VBlank
  bit goff = 0;
  always @(posedge clk) if (rn != 0 && !rst && cyc > 1500000) begin
    if (rend_en ? $urandom_range(0, 1500000) == 0 : $urandom_range(0, rn == 2 ? 2500000 : 60000) == 0) rend_en <= !rend_en;
    if (goff ? $urandom_range(0, rn == 2 ? 2500000 : 15000) == 0 : hx == 7 && (vy == 185 || vy == 188 || vy == 190) && $urandom_range(0, 4) == 0) goff <= !goff;
  end
  task automatic clk1();
    @(posedge clk);
    if (goff && !u.g_busy && !u.sk_v) begin geom_en <= 0; while (goff) @(posedge clk); geom_en <= 1; repeat (4) @(posedge clk); end
  endtask
  initial begin
    void'($value$plusargs("n=%d", nl)); void'($value$plusargs("seed=%d", sd)); void'($value$plusargs("t=%d", ts)); void'($value$plusargs("rend=%d", rn));
    void'($value$plusargs("zero=%d", zr)); void'($value$plusargs("clip=%d", cl)); void'($value$plusargs("ref=%s", rf)); mk = $test$plusargs("mkref");
    if (!mk) begin fd = $fopen(rf, "r"); while ($fscanf(fd, "%d %h", k, hv) == 2) refh[k] = hv; $fclose(fd);
      fd = $fopen({rf, ".l"}, "r"); while ($fscanf(fd, "%d %h", k, hv) == 2) rl[k] = hv[31:0]; $fclose(fd); end
    r = 32'(sd) * 2654435761; q = 32'(ts) * 2654435761 + 7; void'($urandom(ts));
    repeat (30) @(posedge clk); rst <= 0; repeat (400) @(posedge clk);
    wr(12'h350, 32'h001F_0000 | 32'h3F00_0000); wr(12'h354, 32'h0000_7FFF);
    cmd(8'h60, 32'hBFFF0000); cmd(8'h10, 0); wr(12'h454, 0); cmd(8'h10, 2); wr(12'h454, 0); cmd(8'h2A, 0);
    for (int i = 1; i <= nl; i++) begin
      case (rnd(6)) 0: k = int'(rnd(4)); 1: k = 150 + int'(rnd(150)); default: k = 5 + int'(rnd(60)); endcase
      list(k);
      if (!mk && zr == 0 && cl == 0) begin                                           // the swap's time: at once, or anywhere in the next frame and a half
        d = qnd(4) == 0 ? 0 : int'(qnd(400)) * LC + int'(qnd(LC));
        if (qnd(3) == 0) begin d = 0; while (!(vy == 185 + int'(qnd(40)) % 40)) clk1(); end   // or near the VBlank and line 215
        repeat (d) clk1();
      end
      if (cl != 0) begin
        if (!mk) begin while (vy != 191) clk1(); while (vy != 130) clk1(); repeat (int'(qnd(8000)) + 62 * LC - cl) clk1(); end
        for (int j = 0; j < 60; j++) begin
          cmd(8'h20, 32'(i * 77 + j * 13)); cmd(8'h40, 0);
          wr(12'h48C, {crd(j * 3 - 100), crd(100)}); wr(12'h48C, 32'd100); wr(12'h48C, {crd(j * 3 - 90), crd(180)}); wr(12'h48C, 32'd100);
          wr(12'h48C, {crd(j * 3 - 80), crd(110)}); wr(12'h48C, 32'd100);
        end
      end
      cmd(8'h50, 32'(lnm));
      if (mk) begin while (vy != 200) @(posedge clk); while (vy != 1) @(posedge clk); end
      if (nbad > 11) break;
    end
    repeat (3) begin while (vy != 200) @(posedge clk); while (vy != 1) @(posedge clk); end
    if (mk) begin fd = $fopen(rf, "w"); foreach (refh[i]) $fwrite(fd, "%0d %h\n", i, refh[i]); $fclose(fd);
      fd = $fopen({rf, ".l"}, "w"); foreach (rl[i]) $fwrite(fd, "%0d %h\n", i, rl[i]); $fclose(fd); end
    $display("SWEEP PSW %0d lists %0d frames %0d checked %0d skipped %0d a frame late %0d swaps ahead of the model %0d WRONG %0d late lines %0d, shown again %0d of them wrong %0d, signature %h | sorts begun in lines 0-191 by 32: %0d %0d %0d %0d %0d %0d, 192-214: %0d, 215-229: %0d, 230-262: %0d",
             PSW, id, fr, nfr, nskip, nlate, nahead, nbad, nl_late, nrep, nrepbad, sig, phase_n[0], phase_n[1], phase_n[2], phase_n[3], phase_n[4], phase_n[5], phase_n[6], phase_n[7], phase_n[8]);
    $finish;
  end
endmodule
