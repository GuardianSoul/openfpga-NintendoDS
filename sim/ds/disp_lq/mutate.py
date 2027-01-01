#!/usr/bin/env python3
"""The line queue's planted bugs, all in one copy of the source: mutate.py SRC_RTL DST_RTL. tb.cpp's mut=N turns number N on (tb_lq.mut), 0 none."""
import os, sys
D, G, X, M = "ds/nds_disp.sv", "gpu2d/gpu2d.sv", "ds/nds_l3d_xscroll.sv", "$root.tb_lq.mut"
# number: (file, text, what stands there with the bug on, what it is)
BUGS = {
  1: (D, "wire         lq_go  = !lq_on && !lq_ld && !lq_dw && !lq_3w;", "!lq_on && !lq_ld && !lq_3w", "a line doesn't wait for the DMA of the one before"),
  2: (D, "jobs_left != 2'd0 && !px_full) begin", "jobs_left != 2'd0", "a BG job doesn't wait for nds_video's copy"),
  3: (D, "wire         lq_go  = !lq_on && !lq_ld && !lq_dw && !lq_3w;", "!lq_on && !lq_ld && !lq_dw", "a line doesn't wait for its 3D line"),
  4: (D, "ojobs_left == 2'd0 && !bg_busy && !bg_start && !obj_busy && !obj_start\n", "ojobs_left == 2'd0 && !bg_busy && !bg_start", "the DMA doesn't wait for the next line's OBJ"),
  5: (D, "ojobs_left == 2'd0 && !bg_busy && !bg_start && !obj_busy && !obj_start\n", "ojobs_left == 2'd0 && !obj_busy && !obj_start", "nor for the line's own BG"),
  6: (D, "else if (lq_in != lq_end && !(lq_in && lq_n == 3'd7)) lq_n", "lq_in != lq_end", "the count without its stop"),
  7: (D, "lq_wb <= vc[1:0] + {1'b0, t_vbl}; end end", "vc[1:0]", "the bank from VCOUNT's low bits"),
  8: (G, "assign o = mem[{rd_bo, obj_e}];", "mem[{st_bk, obj_e}]", "the OBJ side's state from the newest line"),
  9: (G, ".raddr(RFA'({rd_bk, rf_ra})), .rdata(rf_w));", "RFA'({st_bk, rf_ra})", "the BG side's state from the newest line"),
 10: (D, "if (lq_end) begin lq_on <= 1'b0; lq_oo <= 1'b0; dma_hblank_m <= !lq_x; end", "1'b1", "a DMA pulse for lines the DS has not"),
 11: (D, ".obj_slot(LQ ? !lq_l[0] : obj_slot),", "lq_l[0]", "the next line's sprites in this line's buffer"),
 12: (D, "lq_b <= lq_x && !lq_l[5] ? 2'd3 : lq_l[1:0];", "lq_l[1:0]", "the lines below with other lines' words"),
 13: (D, "else if (lq_h != 3'd0 && !(lq_h == 3'd1 && vwb_busy)) lq_h", "lq_h != 3'd0", "a line doesn't wait for the VRAM word on its way"),
 14: (D, "always_ff @(posedge clk) if (LQ && ld_v && !ld_word[0]) x8_q <= x3d[8];", "~x3d[8]", "the 3D scroll's top bit wrong"),
 15: (G, "if (ld_q && !ld_eng && ld_kq == 5'd1) {px_swap, l3d_x[8]} <= rf_w[RFW-7 -: 2];", "{swap_mut, rf_w[RFW-8]}", "the screens' bit as it is now"),
 16: (D, "wire         lq_lt  = lq_n[2] || lq_n[1] && (lq_n[0] || lq_sb && !lq_gh);", "1'b0", "a line too late is drawn all the same"),
 17: (D, "wire         lq_wk  = !t_vbl || !ff_skip && (s_reset || X230 && x230 && (vc <= 9'd210 || vc >= 9'd244));",
      "!ff_skip && (!t_vbl || s_reset || X230 && x230 && (vc <= 9'd210 || vc >= 9'd244))", "a skipped picture without its DMA pulses"),
 19: (D, "if (lq_in && lq_on && (bg_busy || bg_start || jobs_left != 2'd0)) lq_sb <= 1'b1;", "1'b0", "BG jobs that ran past an HBlank aren't marked"),
 21: (D, "wire         lq_lo  = lq_n[2] || lq_n[1] && (lq_n[0] || lq_so && !lq_gh);", "lq_n[2]", "OBJ jobs of every line, however late"),
 20: (D, "assign st_we   = ld_v && !(LQ && (lq_on && lq_n[2] || LQH && vc[7:5] == 3'b110));", "ld_v && !(LQ && LQH && vc[7:5] == 3'b110)", "a line's words over those of the one that runs"),
 18: (D, "wire         lq_ob  = !lq_l[7] || lq_l[6] == (&lq_l[5:0]);", "1'b1", "OBJ jobs for lines without them"),
 # LQO
 22: (D, ".rd_bo(LQO ? lq_l[1:0] - 2'd1 : lq_b),", "lq_b", "LQO: the OBJ side's state from the bank of the BG's"),
 23: (D, "wire  [7:0]  ol = LQO ? vc[7:0] + {{5{vc[8]}}, 2'b01, vc[8]} : s_reset ? 8'd0 : q_line_p1[7:0];", "s_reset ? 8'd0 : q_line_p1[7:0]", "LQO: the OBJ mosaic's line one line on"),
 24: (D, "wire         lq_og  = LQO ? !lq_oo && lq_ob && !lq_dw && (!lq_ld || !lq_hb && !lq_hq && !ff_on && q == Q_IDLE) : lq_go;", "!lq_oo && lq_ob && !lq_dw", "LQO: OBJ jobs once more in the HBlank"),
 25: (D, "wire         lq_fl  = lq_ld && !lq_oo;", "lq_ld", "LQO: the first line's number moves on under its OBJ jobs"),
 26: (D, "if (lq_in && (LQO ? !lq_ld : lq_on) && (obj_busy || obj_start || ojobs_left != 2'd0)) lq_so <= 1'b1;", "lq_in && (obj_busy || obj_start || ojobs_left != 2'd0)", "LQO: OBJ jobs that ran past their own HBlank are marked"),
 27: (D, "else if (s_l261 || objmosy[x] == objmos[x][1]) begin", "s_reset || objmosy[x] == objmos[x][1]", "LQO: the OBJ mosaic's count starts a line late"),
 28: (D, "if (LQO && c_n == (LQL ? 4'd10 : 4'd8) && !ff_skip) begin", "1'b0", "LQO: the sprites' state isn't taken at the line's end"),
 33: (D, "{2'd0, eng_en(x), dlatch[x][0][5] && dc_bit(x, 12), 8'd0}", "dc_bit(x, 12)", "LQO: the OBJ layer's enable a line early"),
 34: (D, "wire         ff_j = ff_jump && !(LQ && q == Q_RUN);", "ff_jump", "Fast Forward's jump before the step to the next line"),
 46: (D, "wire         lq_3w  = powcnt1[2] && !l3d_next && !ff_skip && lq_bg && lq_n == 3'd1 && (lq_hb || !t_vbl);", "powcnt1[2] && !l3d_next && lq_bg && lq_n == 3'd1 && (lq_hb || !t_vbl)",
      "Fast Forward: each line of a picture that isn't drawn waits for a 3D line"),
 # nds_ff WAIT2D
 43: (D, "ff_late <= LQ && hc[12] && hc[7] && hc[5] && (lq_n[2:1] != 2'd0 || lq_n[0] && !lq_on);", "lq_n[2:1] != 2'd0", "WAIT2D: no wait for the line's DMA or its 3D"),
 44: (D, "ff_late <= LQ && hc[12] && hc[7] && hc[5] && (lq_n[2:1] != 2'd0 || lq_n[0] && !lq_on);", "lq_n[0] && !lq_on", "WAIT2D: no wait for the line before"),
 45: (D, "if (hc == LINE[12:0] - 13'd1 ? !ff_hold : ff_j && dstat[0][1]) hc <= 13'd0;", "1'b1", "WAIT2D: the raster goes on all the same"),
 # LQH, and what nds_gpu3d TXH holds the 3D's reads by
 47: (D, "wire         lq_lt  = lq_n[2] || lq_n[1] && (lq_n[0] || lq_sb && !lq_gh);", "lq_n[2] || lq_n[1] && (lq_n[0] || lq_sb)", "LQH: a line begun in the HBlank is given up"),
 48: (D, "wire         lq_lt  = lq_n[2] || lq_n[1] && (lq_n[0] || lq_sb && !lq_gh);", "lq_n[2] || lq_n[1] && lq_n[0]", "LQH: no line is given up while only one more waits"),
 50: (D, "lq_gu <= LQH && !s_reset && (lq_gu || stat_late);", "1'b0", "LQH: the gentler rule to the end of a picture that is too much for the VRAM"),
 51: (D, "assign st_we   = ld_v && !(LQ && (lq_on && lq_n[2] || LQH && vc[7:5] == 3'b110));", "ld_v && !(LQ && lq_on && lq_n[2])", "LQH: the vertical blank's words under line 191's sprites"),
 52: (D, "assign st_we   = ld_v && !(LQ && (lq_on && lq_n[2] || LQH && vc[7:5] == 3'b110));", "ld_v && !(LQ && (lq_on && lq_n[2] || LQH && t_vbl))", "LQH: line 262's words, for line 0's sprites, are lost too"),
 49: (D, "always_ff @(posedge clk) lq_bh <= LQ && lq_n[2:1] != 2'd0;", "lq_n[2]", "the 3D's reads go on until three lines wait"),
 # LQL
 29: (D, "wire         sp_rl = s_reset && sp_en || LQL && nw[c_n[2:0]];", "s_reset && sp_en", "LQL: a reference point's write isn't taken at the latch"),
 30: (D, "ph <= !sp_en || s_reset || LQL && (c_n[3] || nw[c_n[2:0]]) ? 16'd0 : c_n[0]", "!sp_en || s_reset || LQL && c_n[3]", "LQL: the step added to a point just written"),
 31: (D, "5'd13, 5'd14: ar_ra = LQL ? {4'b0101, q_eng} : {q_eng, 4'd6};", "{q_eng, 4'd6}", "LQL: WINxH as written, not as latched"),
 32: (D, "if ((LQL ? q_postl && pk_ph : q == Q_PRE && !sw_h) && !c_n[3] && !cr) nw[c_n[2:0]] <= 1'b0;", "(q == Q_PRE && !sw_h) && !c_n[3] && !cr", "LQL: the mark of a write is gone at the HBlank"),
 35: (D, "if (hc[12] && hc[7] && hc[5] || ff_jump || ff_skip) begin", "1'b1", "LQL: the latch right behind the HBlank"),
 36: (D, "if (c_n == (LQL ? 4'd10 : 4'd8)) begin c_n <= 4'd0; q <= Q_IDLE; end      // (LQL", "4'd9", "LQL: engine B's WINxH isn't latched"),
 37: (D, "wire         lq_og  = LQO ? !lq_oo && lq_ob && !lq_dw && (!lq_ld || !lq_hb && !lq_hq && !ff_on && q == Q_IDLE) : lq_go;", "!lq_oo && lq_ob && (!lq_ld || !lq_hb && !lq_hq)", "LQO: OBJ jobs don't wait for the DMA of the line before"),
 39: (D, "wire         s_reset = q_reset;", "vc == 9'd262", "the frame's reload ends with line 262, not with the step"),
 42: (D, "wire         po_h = cr || LQO && c_n == 4'd0 && (mp[2] || mp[3]);", "cr", "LQO: the OBJ mosaic's line isn't there yet beside a CPU write"),
 41: (D, ".st_bk(lq_wb)", "vc[1:0] + {1'b0, vc[8] || vc[7:6] == 2'd3}", "LQO: the sprites' state into the next line's bank"),
 40: (D, "wire         lq_og  = LQO ? !lq_oo && lq_ob && !lq_dw && (!lq_ld || !lq_hb && !lq_hq && !ff_on && q == Q_IDLE) : lq_go;", "!lq_oo && lq_ob && !lq_dw && (!lq_ld || !lq_hb && !lq_hq && !ff_on)", "LQO: OBJ jobs start before their state is taken"),
 38: (D, "if (ref_cwe) nw[{e, w[2], w[0]}] <= 1'b1;", "ref_cwe && !(q_postl && pk_ph && !cr && c_n == {1'b0, e, w[2], w[0]})", "LQL: a reference point written at the clock it is latched is lost"),
}
REP = {   # the text as it is with the choice in it
  1: "wire         lq_go  = @;", 2: "@) begin", 3: None, 4: "@\n", 5: None, 6: "else if (@) lq_n", 7: "lq_wb <= @; end end", 8: "assign o = @;", 9: ".raddr(@), .rdata(rf_w));",
 10: "if (lq_end) begin lq_on <= 1'b0; lq_oo <= 1'b0; dma_hblank_m <= @; end", 11: ".obj_slot(LQ ? @ : obj_slot),", 12: "lq_b <= @;", 13: "else if (@) lq_h",
 14: "always_ff @(posedge clk) if (LQ && ld_v && !ld_word[0]) x8_q <= @;".replace("always_ff @", "always_ff \x01"), 15: "if (ld_q && !ld_eng && ld_kq == 5'd1) {px_swap, l3d_x[8]} <= @;",
 16: "wire         lq_lt  = @;", 19: "if (@) lq_sb <= 1'b1;", 21: "wire         lq_lo  = @;", 20: "assign st_we   = @;", 17: "wire         lq_wk  = @;", 18: "wire         lq_ob  = @;",
 22: ".rd_bo(@),", 23: "wire  [7:0]  ol = @;", 24: "wire         lq_og  = @;", 25: "wire         lq_fl  = @;", 26: "if (@) lq_so <= 1'b1;", 27: "else if (@) begin", 28: "if (@) begin",
 47: None, 48: None, 50: "lq_gu <= @;", 51: None, 52: None, 49: "always_ff \x01(posedge clk) lq_bh <= LQ && @;", 46: "wire         lq_3w  = @;", 43: "ff_late <= LQ && hc[12] && hc[7] && hc[5] && (@);", 44: None, 45: "if (hc == LINE[12:0] - 13'd1 ? @ : ff_j && dstat[0][1]) hc <= 13'd0;",
 29: "wire         sp_rl = @;", 30: "ph <= @ ? 16'd0 : c_n[0]", 31: "5'd13, 5'd14: ar_ra = @;", 32: "if (@) nw[c_n[2:0]] <= 1'b0;", 33: "{2'd0, eng_en(x), @, 8'd0}", 34: "wire         ff_j = @;",
 35: "if (@) begin", 36: "if (c_n == @) begin c_n <= 4'd0; q <= Q_IDLE; end      // (LQL", 37: None, 38: "if (@) nw[{e, w[2], w[0]}] <= 1'b1;", 39: "wire         s_reset = @;", 40: None, 41: ".st_bk(@)", 42: "wire         po_h = @;",
}
def main():
    src, dst = sys.argv[1:3]
    files = {}
    todo = {}
    for n, (f, t, m, _) in BUGS.items():
        todo.setdefault((f, t), []).append((n, m))
    for (f, t), ms in todo.items():
        s = files.setdefault(f, open(os.path.join(src, f)).read())
        assert s.count(t) == 1, (ms, s.count(t), t)
        rep = next(REP[n] for n, _ in ms if REP[n])
        a, b = rep.split("@")
        a, b = a.replace("\x01", "@"), b.replace("\x01", "@")
        assert t.startswith(a) and t.endswith(b), (ms, t, a, b)
        e = t[len(a):len(t) - len(b)]
        x = "(" + e + ")"
        for n, m in ms: x = "(%s == 6'd%d ? (%s) : %s)" % (M, n, m, x)
        files[f] = s.replace(t, a + x + b)
    files[G] = files[G].replace("swap_mut", "$root.tb_lq.swap")
    for f, s in files.items():
        os.makedirs(os.path.dirname(os.path.join(dst, f)), exist_ok=True)
        open(os.path.join(dst, f), "w").write(s)
    print("%d planted bugs in %d files" % (len(BUGS), len(files)))
if __name__ == "__main__":
    if len(sys.argv) == 2 and sys.argv[1] == "list":
        for n, b in BUGS.items(): print(n, b[3])
    else: main()
