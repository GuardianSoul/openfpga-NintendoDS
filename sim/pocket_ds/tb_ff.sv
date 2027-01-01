`timescale 1ns/1ps
// Fast Forward (sim/pocket_ds/ff_test.py): nds_ff and nds_video with a model of nds_disp's raster, SDRAM and a DS that is
// idle at random. Every pixel carries its drawn frame's number, line and screen, so each picture the Pocket gets is checked: every
// pixel where it belongs, each screen from one DS frame (no tear), both from the same one (Large Bottom while off: the top
// screen one frame older, as ever, or in the first live frame after it the last one shown), frames in order; on, no line drawn before its 3D is ready, the first frame and a captured one at the DS's pace; off again, the rasters one
// (nds_ff's own check) and every DS frame drawn and shown. Two "on" stretches and a change of layout per round.
module tb_ff;
    parameter bit W2 = 1;                                       // nds_ff WAIT2D
    parameter bit NOLEAD = 1; localparam L = NOLEAD ? 0 : 1;    // no black line before the picture (nds_video)
    function automatic integer lines(input integer m); return m == 0 || m == 6 ? 384 : m == 1 ? 474 : m <= 5 ? 192 : m <= 8 ? 460 : 576; endfunction
    integer ROUNDS, FROM; initial begin if (!$value$plusargs("rounds=%d", ROUNDS)) ROUNDS = 11; if (!$value$plusargs("from=%d", FROM)) FROM = 0; end
    reg clk = 0; always #5 clk = !clk;
    reg rst = 1, req = 0; integer cyc = 0;
    localparam LINE = 4260, HBL = 3216;
    // ---- the DS's raster, as nds_disp's
    reg [12:0] hc = 0; reg [8:0] vc = 0; reg hbf = 0, ls = 0;
    wire jump, hold, skip, go3d, o_ls, on, want, first, store, flip, fresh, take; wire [8:0] o_vc;
    reg idle = 0, cap = 0, capture = 0; integer busy = 0;
    wire t_line = hc == 0, t_hbl = hc == HBL;
    integer dsf = 0, jumps = 0, djumps = 0, drawn = 0, skips = 0, caps = 0;
    reg fsk = 0, fst = 0;                                       // this DS frame: not drawn; stored
    always @(posedge clk) begin
        ls <= 0;
        if (rst) begin hc <= 0; vc <= 0; hbf <= 0; end
        else begin
            if (hc == LINE - 1 ? !hold : jump && hbf) hc <= 0; else if (jump) hc <= HBL; else if (hc != LINE - 1) hc <= hc + 1;
            if (jump) jumps <= jumps + 1;
            if (jump && !skip && !(vc >= 192 && vc < 215)) begin djumps <= djumps + 1; if (first || cap) bad("a jump inside a frame at the DS's pace"); end
            if (t_line) begin
                vc <= vc == 262 ? 0 : vc + 1; ls <= 1; hbf <= 0;
                if (vc == 262) begin
                    dsf <= dsf + 1; if (skip) skips <= skips + 1; else drawn <= drawn + 1;
                    if (cap && !skip) begin cap <= 0; caps <= caps + 1; end
                end
                if (vc == 200) cap <= capture && $urandom % 2 == 0;
            end
            if (t_hbl) hbf <= 1;
        end
    end
    // the 3D lines: ready one after another from line 215 on, at most three ahead of the one needed next; a line takes the
    // 2D engines from the HBlank to its last pixel
    integer need = 192, rdyl = 0, rw3 = 0; wire vbusy;
    wire drawing = vc < 192 && !skip && hc >= HBL && hc < 4248;
    wire rdy = need < 192 && rdyl > need;
    always @(posedge clk) begin
        if (rw3 != 0) rw3 <= rw3 - 1; else if (need < 192 && rdyl < need + 3) begin rdyl <= rdyl + 1; rw3 <= 300 + $urandom % 3600; end
        if (vc < 192 && !skip && hc == HBL + 4 && !rst) begin if (!rdy && need < 192) bad("a line drawn before its 3D"); need <= need + 1; end
        if (ls && vc == 215 && go3d) begin need <= 0; rdyl <= 0; rw3 <= 4000; end
    end
    // the game's swaps: one a frame, every second frame (then only the frames after one are drawn), every third or none, by the round
    integer swm = 0, sf = 0, alt = 0; reg sw = 0;
    always @(posedge clk) begin
        sw <= ls && vc == 193 && (swm == 1 || swm == 2 && sf % 2 == 0 || swm == 3 && sf % 3 == 0);
        if (ls && vc == 193) sf <= sf + 1;
        if (sw) alt <= 0; else if (ls && vc == 216) alt <= alt + 1;       // (0: this frame came after a swap)
        if (ls && vc == 216 && swm == 2 && on && !first && !skip && !cap && dsf > 2) begin n_alt <= n_alt + 1; if (alt != 0) bad("the frame without a new 3D picture is drawn"); end
    end
    integer n_alt = 0;
    // the game saves now and then: no line passes faster, and it is on again afterwards
    reg slow = 0; reg [2:0] slow_q = 0; integer sl_n = 0, sl_t = 0;
    always @(posedge clk) begin
        slow_q <= {slow_q[1:0], slow};
        if (jump && &slow_q) bad("a jump while the game saves");
        if (sl_t != 0) sl_t <= sl_t - 1; else begin slow <= !slow && on && mode != 0 && mode != 6; sl_t <= slow ? 300000 + $urandom % 1500000 : 20000 + $urandom % 300000; if (slow) sl_n <= sl_n + 1; end
    end
    // ... or the save program runs (ssb): the same for both
    reg ssb = 0; always @(posedge clk) if (!slow) ssb <= $urandom % 2;
    // WAIT2D: now and then a line's picture has not begun at its end, for up to 7,000 clocks; or for 40,000. The raster waits there until it has, as long
    // as the jumps since the DS's last VBlank have saved that time (cr: what is left of it; nds_ff counts it in lines, 15 at most); and it waits nowhere
    // else but for the output in line 214: not in the first frame, while the save program runs, or off. So no DS frame is longer than 263 lines (fl, from
    // VBlank to VBlank), but for the one in which it goes off (f214), which can be two
    // (ahead: by how much the DS is ahead of the output. A game without a pause gets no jump, so no wait either, and goes off without one: n_sync)
    reg late = 0, f214 = 0, fa = 0; integer ahead = 0, n_sync = 0, lt = 0, wt = 0, n_wait = 0, n_lim = 0, cr = 0, c192 = 0, lmax = 0, lmax2 = 0;
    wire w2 = W2 && on && !first && !(slow && ssb);
    always @(posedge clk) if (!rst) begin
        if (hc == LINE - 6) begin d2 = $urandom; lt <= d2 % 12 == 0 ? 1 + (d2 >> 8) % 7000 : d2 % 600 == 1 ? 40000 : 0; end else if (lt != 0) lt <= lt - 1;
        late <= hc >= LINE - 5 && lt != 0;
        wt <= hc == LINE - 1 && hold ? wt + 1 : 0;
        if (hc == LINE - 1 && vc != 214) begin
            if (!hold && late && w2) begin if (cr > 3 * LINE + 8) bad("a line ends before its picture has begun, with time left"); else n_lim <= n_lim + 1; end
            if (hold && !w2) bad("the raster waits at the DS's own pace");
            if (wt == 16 * LINE) bad("the raster stands still");
            if (hold && wt == 0) n_wait <= n_wait + 1;
        end
        if (on && hc == LINE - 1 && vc == 214 && !ff.rq && !f214) begin f214 <= 1; fa <= ahead > 0; end
        if (!on) ahead = 0; else ahead = ahead + (hc == LINE - 1 ? (hold ? -1 : 0) : jump ? (hbf ? LINE : HBL) - hc - 1 : 0);
        if (ahead < 0) bad("the DS falls behind the output");
        if (ls && vc == 192) begin
            cr = 0; c192 <= cyc; f214 <= 0;
            if (c192 != 0 && !f214 && cyc - c192 > lmax) lmax <= cyc - c192;
            if (c192 != 0 && f214 && cyc - c192 > lmax2) lmax2 <= cyc - c192;
            if (c192 != 0 && cyc - c192 > (f214 && fa ? 2 : 1) * 263 * LINE) bad($sformatf("a DS frame of %0d clocks", cyc - c192));
            n_sync <= n_sync + (f214 && !fa);
        end else begin
            cr = cr + (hc == LINE - 1 ? (hold ? -1 : 0) : jump ? (hbf ? LINE : HBL) - hc - 1 : 0);
            if (cr > 13 * LINE) cr = 13 * LINE;
        end
    end
    reg [31:0] d2;
    nds_ff #(.WAIT2D(W2)) ff (.clk, .rst, .req, .ss_busy(slow && ssb), .slow(slow && !ssb), .late, .sw, .rdy, .idle(idle && !drawing && !vbusy), .ev(t_line || t_hbl), .ds_ls(ls), .ds_vc(vc), .cap, .jump, .hold, .skip, .go3d,
        .take, .o_ls, .o_vc, .on, .want, .first, .store, .flip, .fresh, .spd);
    // the mark: its speed is the DS's frames against the clock since the last one, and its digits read back from the picture
    wire [7:0] spd; reg [7:0] spd_q = 8'h10, spd_p = 8'h10, spd_v = 8'h10, spd_s = 8'h16; integer cset = 0, nset = 0; reg [7:0] sets [0:4] = '{8'h25, 8'h37, 8'h48, 8'h90, 8'h16}; integer t215s = 0, c215 = 0, n_spd = 0, n_mark = 0, top = 0, wn_q = 0; real sp;
    always @(posedge clk) begin
        if (ls && vc == 215) t215s <= t215s + 1;
        wn_q <= ff.wn;
        if (on && ff.wn == 0 && wn_q != 0) begin                  // (a new speed)
            sp = (t215s - top) * 263.0 * 4260 / (cyc - c215);
            if (sp > 9.9) sp = 9.9;
            if (spd[7:4] + spd[3:0] / 10.0 > sp + 0.06 || spd[7:4] + spd[3:0] / 10.0 < sp - 0.16) bad($sformatf("the mark's speed %h, not %f", spd, sp));
            n_spd <= n_spd + 1;
        end
        // (nds_video gets that speed in the layouts that stay on long enough for one, 0 and 6, else set ones with every digit)
        if (!on) cset <= cyc;
        else if (ls && vc == 215 && !(mode == 0 || mode == 6) && cyc - cset > 3 * 263 * 4260) begin cset <= cyc; nset <= nset + 1; spd_s <= sets[nset % 5]; end
        spd_v <= mode == 0 || mode == 6 ? spd : spd_s;
        if (spd_v != spd_q) begin spd_p <= spd_q; spd_q <= spd_v; end
        if (!on || ff.wn == 0 && wn_q != 0) begin c215 <= cyc; top <= t215s; end
    end
    function automatic [14:0] fnt(input [3:0] c);
        string g[12] = '{"###|#.#|#.#|#.#|###", ".#.|##.|.#.|.#.|###", "###|..#|###|#..|###", "###|..#|###|..#|###", "#.#|#.#|###|..#|..#", "###|#..|###|..#|###",
                         "###|#..|###|#.#|###", "###|..#|..#|..#|..#", "###|#.#|###|#.#|###", "###|#.#|###|..#|###", "...|...|...|...|.#.", "...|#.#|.#.|#.#|..."};
        for (int k = 0; k < 15; k++) fnt[14 - k] = g[c][k + k / 3] == "#";
    endfunction
    function automatic bit dot(input [7:0] v, input integer l, input integer px);    // the mark's pixel for speed v
        integer c, gx, gy; reg [14:0] g;
        c = px / 8; gx = (px % 8) / 2 - 1; gy = l / 2 - 1; g = fnt(c == 0 ? v[7:4] : c == 1 ? 4'd10 : c == 2 ? v[3:0] : 4'd11);
        dot = gx >= 0 && gy >= 0 && gy < 5 && g[14 - (3 * gy + gx)];
    endfunction
    integer mk_seen = 0, mk_id = 0, ons = 0, offs = 0; reg [2:0] mk_ok = 0; reg [15:0] px16; reg [7:0] spd_c = 8'h10;   // this picture's pixels there; they are the game's, this speed's mark, the last one's
    wire mk_scr = mode == 3 || mode == 5 || mode == 8;
    // idle: a few short pieces of work a line, more or fewer by the round
    always @(posedge clk) if ($urandom % 512 == 0) idle <= $urandom % 100 >= busy;
    // ---- the 2D engines' lines: drawn in the HBlank, engine A's then B's
    reg px_valid = 0, px_eng = 0, swap = 1; reg [7:0] px_line = 0, px_x = 0; reg [17:0] px_rgb = 0;
    function automatic [17:0] col(input [4:0] f, input bit s, input [7:0] l, input [7:0] x);
        reg [4:0] r, b; reg [5:0] g;
        r = x[0] ? l[4:0] : f; g = x[0] ? {l[5], x[4:0]} : x[5:0]; b = {s, x[7:6], l[7:6]};
        col = {b, b[4], g, r, r[4]};
    endfunction
    wire [12:0] pc = hc - 13'd3220;                             // (1,024 clocks for the two lines, inside the line)
    always @(posedge clk) begin
        px_valid <= vc < 192 && !skip && hc >= 3220 && hc < 4244 && !hc[0];
        px_eng <= pc[9]; px_line <= vc[7:0]; px_x <= pc[8:1];
        px_rgb <= col(5'(drawn), px_eng_n == swap, vc[7:0], pc[8:1]);   // (engine A is the top screen with swap: screen 1, the bottom, is the other)
    end
    wire px_eng_n = pc[9];
    // ---- SDRAM
    reg [31:0] mem [0:131071]; wire w_req, r_req; wire [23:0] w_addr, r_addr; wire [31:0] w_data; reg w_ack = 0, r_ack = 0, r_rvalid = 0; reg [31:0] r_rdata = 0;
    integer ww = 0, rw = 0, left = 0; reg [23:0] ra;
    always @(posedge clk) begin
        w_ack <= 0; r_ack <= 0; r_rvalid <= 0;
        if (w_req && !w_ack) begin if (ww == 0) begin w_ack <= 1; mem[w_addr[16:0]] <= w_data; ww = $urandom % 8; end else ww = ww - 1; end
        if (left != 0) begin r_rvalid <= 1; r_rdata <= mem[ra[16:0]]; ra = ra + 1; left = left - 1; end
        else if (r_req && !r_ack) begin if (rw == 0) begin r_ack <= 1; ra = r_addr; left = 4; rw = $urandom % 20; end else rw = rw - 1; end
    end
    // ---- the picture
    reg [1:0] layout_in = 0, rot = 0, big21 = 0; reg gap = 0, pip = 0; integer mode = 0;
    reg vid_t = 0; always @(posedge clk) begin cyc <= cyc + 1; vid_t <= cyc[1:0] == 3 || cyc[1:0] == 0; end
    wire [15:0] under; wire [1:0] lay; wire [23:0] rgb; wire de, hs, vs, fp, sk;
    nds_video #(.VID2X(1), .S21(1), .STK_FLIP(1), .FF(1), .ROOM(1), .NOLEAD(NOLEAD)) dut (.clk, .reset(rst), .vid_t, .layout_in, .rotation(rot), .gap, .dbl_in(mode == 7 || mode == 8),
        .pip(mode == 8 && !want), .pos(3'd1), .alpha(2'd0), .card(1'b0), .fill(1'b0), .touch(1'b0), .mic(1'b0), .pen(1'b0), .cur_x(8'd0), .cur_y(8'd0), .cur_col(3'd0),
        .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .line_start(o_ls), .vcount(o_vc), .swap, .frame_pulse(fp),
        .ff_on(on), .ff_first(first), .ff_store(store), .ff_flip(flip), .ff_fresh(fresh), .ff_take(take), .ff_vbusy(vbusy), .ff_spd(spd_v),
        .w_req, .w_addr, .w_data, .w_ack, .w_hot(), .r_req, .r_addr, .r_ack, .r_rvalid, .r_rdata, .underruns(under), .layout(lay),
        .rgb, .de, .hs, .vs, .big21, .skip(sk));
    integer smalls = 0, errs = 0, x = 0, y = 0, pics = 0, good = 0, changed = 0, last = -1, quiet = 0, since = 0, same = 0, ffpics = 0, d, round = 0, seen_on = 0, seenmode = 0;
    integer id [0:1]; reg upd = 0, vs_q = 0, de_q = 0; reg blank;
    task bad(input string s); if (errs < 6) $display("ERROR %s: mode %0d DS frame %0d output line %0d, picture line %0d x %0d, on %b, rgb %h", s, mode, dsf, o_vc, y, x, on, rgb); errs++; if (errs == 200) begin $display("FF FAIL: stopped at 200 errors"); $finish; end endtask
    // where a picture's pixel comes from: screen, line, x (scr < 0: black)
    integer scr, sl, sx, y1, short_n = 0;     // (y1: the picture's line, 1 the first; 0 the black line before it, if any)
    task where; begin
        scr = -1; sl = 0; sx = x; y1 = y + 1 - L;
        case (mode)
            0: if (y1 >= 1 && y1 <= 192) begin scr = 0; sl = y1 - 1; end else if (y1 >= 193 && y1 <= 384) begin scr = 1; sl = y1 - 193; end
            1: if (y1 >= 1 && y1 <= 192) begin scr = 0; sl = y1 - 1; end else if (y1 >= 283 && y1 <= 474) begin scr = 1; sl = y1 - 283; end
            2: if (y1 >= 1 && y1 <= 192) begin scr = 0; sl = y1 - 1; end
            3: if (y1 >= 1 && y1 <= 192) begin scr = 1; sl = y1 - 1; end
            4: if (y1 >= 1 && y1 <= 192) begin scr = 0; sl = 192 - y1; sx = 255 - x; end            // one screen turned right: slot 4 turned over
            5: if (y1 >= 1 && y1 <= 192) begin scr = 1; sl = 192 - y1; sx = 255 - x; end
            6: if (y1 >= 1 && y1 <= 192) begin scr = 1; sl = 192 - y1; sx = 255 - x; end            // stacked turned right
               else if (y1 >= 193 && y1 <= 384) begin scr = 0; sl = 384 - y1; sx = 255 - x; end
            9: if (y1 >= 1 && y1 <= 384) begin scr = 0; sl = (y1 - 1) / 2; sx = x / 2; end           // Large Top
               else if (y1 >= 385 && y1 <= 576 && x >= 128 && x < 384) begin scr = 1; sl = y1 - 385; sx = x - 128; end
            10: if (y1 >= 1 && y1 <= 192 && x >= 128 && x < 384) begin scr = 0; sl = y1 - 1; sx = x - 128; end   // Large Bottom
               else if (y1 >= 193 && y1 <= 576) begin scr = 1; sl = (y1 - 193) / 2; sx = x / 2; end
            default: if (mode == 8 && dut.pip_l && y1 >= 269 && y1 <= 460 && x >= 128 && x < 384) begin scr = 0; sl = y1 - 269; sx = x - 128; end    // ... with its small screen
               else if (y1 >= 1 && y1 <= 384) begin scr = mode - 7; sl = (y1 - 1) / 2; sx = x / 2; end   // Picture in Picture's canvas, the small screen's place below
        endcase
    end endtask
    reg [17:0] w; integer f;
    always @(posedge clk) begin
        upd <= dut.ph || (dut.fast1 && dut.ph2);
        if (upd && !rst) begin
            vs_q <= vs; de_q <= de;
            if (vs && !vs_q) begin
                if (quiet >= 3 && mk_seen != 0) begin
                    if (mk_ok == 0) bad($sformatf("the mark is neither %h nor %h", spd_q, spd_p));
                    if (mk_ok[0] && mk_ok[2:1] == 0 && mk_id != id[int'(mk_scr)]) bad("the mark's place is from another frame");
                    if (mk_ok[2:1] != 0) n_mark = n_mark + 1;
                    ons = on ? ons + 1 : 0; offs = want ? 0 : offs + 1;
                    if (ons > 4 && mk_ok[2:1] == 0) bad("no mark");
                    if (offs > 4 && !mk_ok[0]) bad("a mark while off");
                end
                mk_seen = 0;
                if (quiet >= 3) begin                          // (a picture that began and ended in one layout)
                    pics++; seenmode |= 1 << mode;
                    if (y != lines(mode) + 2 * L) begin short_n++; bad($sformatf("%0d DE lines", y)); end
                    if (id[0] >= 0 || id[1] >= 0) begin
                        if (id[0] >= 0 && id[1] >= 0 && id[0] != id[1] && !(mode == 10 && !dut.ffd_g && (((id[1] - id[0]) & 31) == 1 || (since < 2 && ((id[1] - id[0]) & 31) < 28)))) bad($sformatf("the screens' frames differ, %0d %0d", id[0], id[1]));
                        f = id[1] >= 0 ? id[1] : id[0];
                        d = last < 0 ? 1 : (f - last) & 31;
                        if (d > 20) bad($sformatf("an older frame, %0d after %0d", f, last));
                        if (d == 0) same = same + 1; else begin same = 0; changed++; end
                        if (same > 3) bad("the picture stands still");
                        since = want ? 0 : since + 1;
                        if (since > 4 && d != 1) bad($sformatf("off: frame %0d after %0d", f, last));
                        last = f; good++; if (on) ffpics++; if (mode == 8 && id[0] >= 0) smalls++;
                    end else bad("an empty picture");
                end else last = -1;
                quiet = quiet + 1; x <= 0; y <= 0; id[0] = -1; id[1] = -1;
            end else if (de && !sk) begin
                if (quiet >= 3) begin
                    where();
                    if (scr < 0) begin if (rgb != 0 && y1 != 0) bad("not black"); end
                    else if (scr == int'(mk_scr) && sl < 16 && sx < 32) begin       // the mark's place: the game's picture, or the mark
                        if (mk_seen == 0) begin mk_id = -1; mk_ok = 3'b111; end
                        if (mk_id < 0 && !sx[0]) mk_id = rgb[23:19];
                        if (spd_c != spd_q) begin mk_ok[2] = mk_ok[1]; mk_ok[1] = mk_seen == 0; spd_c = spd_q; end      // (a new speed inside the mark)
                        mk_seen = mk_seen + 1; w = col(5'(mk_id), scr != 0, 8'(sl), 8'(sx)); px16 = {rgb[7:3], rgb[15:10], rgb[23:19]};
                        if (px16 != {w[17:13], w[11:6], w[5:1]}) mk_ok[0] = 0;
                        if (px16 != {16{dot(spd_q, sl, sx)}}) mk_ok[1] = 0;
                        if (px16 != {16{dot(spd_p, sl, sx)}}) mk_ok[2] = 0;
                    end else begin
                        if (!sx[0]) begin f = rgb[23:19]; if (id[scr] < 0) id[scr] = f; else if (id[scr] != f) begin bad($sformatf("a tear, screen %0d line %0d: %0d in %0d", scr, sl, f, id[scr])); id[scr] = f; end end
                        w = col(5'(id[scr]), scr != 0, 8'(sl), 8'(sx));
                        if ({rgb[7:3], rgb[15:10], rgb[23:19]} != {w[17:13], w[11:6], w[5:1]}) bad($sformatf("a pixel, want screen %0d line %0d x %0d (%h)", scr, sl, sx, w));
                    end
                end
                x <= x + 1;
            end else if (!de && de_q) begin x <= 0; y <= y + 1; end
        end
    end
    task frames(input integer n); repeat (n) @(posedge fp); repeat ($urandom % (263 * LINE)) @(posedge clk); endtask
    integer d0, o0, fwd_ds = 0, fwd_o = 0; integer un0;
    initial begin
        for (d = 0; d < 131072; d++) mem[d] = 0;
        repeat (20) @(posedge clk); rst <= 0;
        for (round = FROM; round < FROM + ROUNDS; round++) begin
            @(posedge fp); repeat (100) @(posedge clk);
            quiet = 0; since = 0;
            mode = round % 11; swm = round == FROM ? 2 : $urandom % 4; layout_in <= mode == 2 || mode == 4 || mode == 7 ? 1 : mode == 3 || mode == 5 || mode == 8 ? 2 : 0;
            rot <= mode >= 4 && mode <= 6 ? 2 : 0; gap <= mode == 1; big21 <= mode == 9 ? 2'b01 : mode == 10 ? 2'b11 : 0;
            busy = $urandom % 4 == 0 || $test$plusargs("idle") ? 0 : mode == 4 || mode == 9 ? 100 : $urandom % 101; capture <= $urandom % 3 == 0;
            frames(4);
            req <= 1; frames(2); d0 = dsf; o0 = pics; frames(5 + $urandom % 3 + ($test$plusargs("idle") ? 20 : mode == 0 || mode == 6 ? 45 : 0)); fwd_ds += dsf - d0; fwd_o += pics - o0;
            req <= 0; frames($urandom % 4);
            req <= 1; frames($urandom % 3); req <= 0; frames(6);
            if (on || want) bad("still on");
        end
        $display("%s: %0d pictures (%0d while on, %0d with a new frame), %0d DS frames in %0d pictures while on, %0d drawn, %0d not, %0d captures, %0d jumps (%0d in drawn frames), %0d with the mark, %0d speeds, %0d saves, %0d drawn for their swap, %0d with the small screen, %0d waits for a line (%0d given up), the longest DS frame %0d (%0d going off; %0d times off without a wait), %0d late lines, modes %b, %0d errors",
            errs == 0 && under == 0 && (W2 ? n_wait > 20 && n_lim > 0 : n_wait == 0) && ffpics > ROUNDS * 4 && (smalls > 5 || !seenmode[8]) && skips > ROUNDS && djumps > 100 && n_mark > ROUNDS && n_alt > 3 && (sl_n > 1 || !(seenmode[1] || seenmode[7])) && (n_spd > 1 || !(seenmode[0] || seenmode[6])) && $countones(seenmode) == (ROUNDS < 11 ? ROUNDS : 11) ? "FF PASS" : "FF FAIL", good, ffpics, changed, fwd_ds, fwd_o, drawn, skips, caps, jumps, djumps, n_mark, n_spd, sl_n, n_alt, smalls, n_wait, n_lim, lmax, lmax2, n_sync, under, seenmode, errs);
        $finish;
    end
endmodule
