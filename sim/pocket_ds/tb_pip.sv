`timescale 1ns/1ps
// Picture in Picture's canvas (nds_video cv, the maintainer 2026-12-21; the small screen hidden too since 2026-12-22) seen as the APF
// scaler sees it (tb_video_layout's way): every pixel of EVERY canvas, the first after a change too, against a model of what
// the DS drew. The small screen hides, shows, moves and changes its transparency, the screens swap, Touch: Mark Points comes
// and goes and other layouts come between, at random DS lines, every frame or a few frames apart.
//   transparency 0, 25, 50, 75, 100%; 100% as core_top_ds does it: pip off, the place kept (hidden: pip off, place 3)
//   canvas 512 x 460 (NOLEAD 0: + a lead and a pad line); large screen (row 0, 38 or 76; hidden: 38) doubled; small one 256 x 192
//   bottom places: VS in DS frame f, both screens f; the others: VS in f's blank, large f + 1, small f
// A canvas must be, whole, one of the settings in force between the end of the picture before it and its own VS. (After the
// marks, whose picture is in the small screen's buffer, a place that starts before DS line 0 may show one canvas without it.)
// After those frames a walk (+walk=0: none) shows, from hidden, every place, transparency and large screen not seen yet, in order.
// Also: slot 5, 460 (462) DE lines and, without the lead line, one HS per DE line in every canvas, every VS-to-VS interval an even number of DE lines, the next canvas within
// 290 DS lines (but from a bottom place to a top one), no late lines.
// -GX230=1: Fill Screen's 230 real lines (nds_video X230): the large screen alone, in the middle, and engine A sends the 19 lines above and below it
// too (DS lines 244-262 and 192-210) in some pictures and not in others: shown with their own picture, else black; other layouts between, none of it
// in them. +small=1: with Picture in Picture's small screen in all its places and the marks too, the 230 lines (mid) coming and going. +flip=1: the screens change places every DS frame: never shown. +flip=N: ... every N frames: not in the 7 pictures after it
module tb_pip;
    parameter bit X230 = 0;
    parameter bit NOLEAD = 1;               // no black line before the picture, and then none after it (0: as it was)
    localparam L = NOLEAD ? 0 : 1, H = 460 + 2 * L;
    parameter FRAMES = 900;                 // (+frames=N)
    integer nfr, walk = 1, walking = 0;
    reg clk = 0; always #5 clk = !clk;
    reg reset = 1, vid_t = 0, px_valid = 0, px_eng = 0, line_start = 0, swap = 0, dbl = 0, pip = 0, card = 0, gap = 0, fill = 0;
    reg [1:0] lay_in = 1, rotation = 0, big21 = 0, alpha = 0;
    reg [2:0] pos = 0;
    reg mid = 0, midon = 1; integer withs = 0, psm [0:7];      // (mid: Fill Screen is on; psm: canvases seen with it and the small screen, by place)
    reg [7:0] px_line = 0, px_x = 0; reg [17:0] px_rgb = 0; reg [8:0] vcount = 0;
    reg w_ack = 0, r_ack = 0, r_rvalid = 0; reg [31:0] r_rdata = 0, mem [0:131071], mk [0:24575], sum = 0;   // (mk: the marks as drawn; sum: every output, every clock)
    wire fp, w_req, w_hot, r_req, de, hs, vs, skip; wire [23:0] w_addr, r_addr, rgb; wire [31:0] w_data; wire [15:0] under; wire [1:0] lay;
    nds_video #(.X230(X230), .VID2X(1), .S21(1), .STK_FLIP(1), .NOLEAD(NOLEAD)) dut (.clk, .reset, .vid_t, .layout_in(lay_in), .rotation, .gap, .dbl_in(dbl), .pip, .pos, .mid, .alpha,
        .card, .fill, .big21, .touch(1'b0), .mic(1'b0), .pen(1'b0), .cur_x(8'd0), .cur_y(8'd0), .cur_col(3'd0),
        .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .line_start, .vcount, .swap, .frame_pulse(fp), .w_req, .w_addr, .w_data, .w_ack, .w_hot,
        .r_req, .r_addr, .r_ack, .r_rvalid, .r_rdata, .underruns(under), .layout(lay), .rgb, .de, .hs, .vs, .skip);
    integer cyc = 0, hc = 0, vc = 262, frames = 0, left = 0, wait_r = 0, wait_w = 0, i, at = 100, hold = 5, since = 0, errs = 0, vph = 0;
    integer hs_bad = 0, hs_max = 0, canv_n = 0, canv_f = 0, odd_n = 0, ivals = 0, len_bad = 0, pix_bad = 0, seen = 0, cards = 0, per_bad = 0, slow = 0, long_n = 0, chk [0:79], hid [0:1], moved [0:7], noshow = 0, miss = 0, leak = 0;
    reg fire = 0, canv = 0, shown = 0, mark = 0, big = 0; reg [2:0] place = 0, al = 0;
    reg [6:0] comb = 0;                     // every place, transparency and large screen, each shown from hidden
    // the settings' history: {canvas, marks, small screen (or the marks' picture), place, transparency (4: 100%)} from cycle ct on
    reg [9:0] cf [0:63]; integer ct [0:63], cn = 0, card_cyc = -10000000; integer sw_at = 200; reg lay_f [0:7], xen_f [0:7], sw_f [0:7]; integer flip = 0, since_sw = 100, ssw_f [0:7], x_seen = 0, x_none = 0;
    reg [23:0] ra; string dump;
    function automatic [17:0] pxh(input integer f, input integer e, input integer l, input integer x);
        reg [31:0] h; h = f * 32'h9E3779B1 ^ e * 32'h85EBCA77 ^ l * 32'hC2B2AE3D ^ x * 32'h27D4EB2F; h = h ^ (h >> 15); h = h * 32'h2C1B3C6D; return h[17:0] ^ h[31:14];
    endfunction
    initial begin for (i = 0; i < 131072; i++) mem[i] = $urandom; for (i = 0; i < 80; i++) chk[i] = 0; for (i = 0; i < 64; i++) begin cf[i] = 0; ct[i] = 0; end for (i = 0; i < 8; i++) moved[i] = 0; hid[0] = 0; hid[1] = 0;
        if (!$value$plusargs("small=%d", withs)) withs = 0; for (i = 0; i < 8; i++) psm[i] = 0;
        if (!$value$plusargs("flip=%d", flip)) flip = 0; for (i = 0; i < 8; i++) begin xen_f[i] = 0; sw_f[i] = 0; ssw_f[i] = 100; end
        if (!$value$plusargs("dump=%s", dump)) dump = ""; if (!$value$plusargs("ph=%d", vph)) vph = 0; if (!$value$plusargs("frames=%d", nfr)) nfr = FRAMES; if (!$value$plusargs("walk=%d", walk)) walk = 1; end
    always @(posedge clk) begin
        cyc <= cyc + 1; vid_t <= ((cyc + vph) >> 1) & 1;
        if (cyc == 20) reset <= 0;
        line_start <= 0; px_valid <= 0;
        hc = hc == 4259 ? 0 : hc + 1;
        if (hc == 0) begin
            vc = vc == 262 ? 0 : vc + 1;
            if (vc == 0) begin
                frames++; since++;
                if (frames >= nfr) begin
                    count(); if (walk == 0 || miss == 0 || frames >= nfr + 1200) begin report(); $finish; end
                    if (!walking) begin $display("walk from DS frame %0d: %0d not seen yet", frames, miss); fire = 0; end
                    walking = 1;
                end
                if (card && !mark && since == 3) begin mark = 1; drive(); end       // the marks' picture is drawn: it shows
                if (walking) begin                                               // on as soon as the canvas asked for has gone out
                    if (!fire && (!canv || card || since > 8 || since >= 2 && (shown ? chk[comb] != 0 && moved[place] != 0 : was_hid))) begin at = $urandom % 263; fire = 1; end
                end else if (hold <= 0) begin at = $urandom % 8 ? $urandom % 263 : $urandom % 3; fire = 1; end else hold--;
            end
            line_start <= 1; vcount <= vc;
        end
        if (hc == 1 && vc == 0) lay_f[frames % 8] = lay_in == 2;                 // the frame's large screen
        if (fire && vc == at && hc == 1 + at * 13) begin
            fire = 0; since = 0; hold = $urandom % 4; i = $urandom % 16;
            if (walking) begin
                if (!canv) begin canv_n++; canv_f = frames; end
                if (canv && !card && !shown) begin shown = 1; place = comb / 10; al = comb / 2 % 5; end
                else begin shown = 0; for (i = 0; i < 80 && chk[comb] != 0; i++) comb = (comb + 13) % 80; big = comb[0]; end
                fill <= 0; rotation <= 0; big21 <= 0; gap <= 0; canv = 1; card = 0; mark = 0;
            end else if (canv && !card && i < 12) begin
                if (i < 8 && shown) begin shown = 0; comb = (comb + 13) % 80; big = comb[0]; end
                else if (i < 8 || !shown && i < 10) begin shown = 1; place = comb / 10; al = comb / 2 % 5; end
                else if (i < 10) begin if ($urandom % 2) place = place + ($urandom % 2 ? 1 : 7); else al = $urandom % 5; end
                else big = !big;
            end else if (i % 4 == 3 && canv) begin                               // another layout
                canv = 0; card = 0; mark = 0; hold = 2 + $urandom % 3;
                if ($urandom % 3 == 0) begin fill <= $urandom; rotation <= $urandom % 3; big21 <= 0; gap <= 0; lay_in <= 1 + $urandom % 2; end
                else begin fill <= 0; lay_in <= 0; i = $urandom % 5; big21 <= i == 0 ? 1 : i == 1 ? 3 : 0; gap <= i == 2; rotation <= i >= 3 ? i - 2 : 0; end
            end else begin
                if (!canv) begin canv_n++; canv_f = frames; shown = $urandom % 4 != 0; end
                fill <= 0; rotation <= 0; big21 <= 0; gap <= 0; canv = 1; mark = 0;
                card = !card && i % 4 != 1; if (card) hold = 5 + $urandom % 3;
            end
            if (withs != 0 && $urandom % 5 == 0) midon = !midon;
            // (now and then the next change in this same frame)
            if (!walking && canv && !card && $urandom % 6 == 0 && at < 240) begin at = at + 1 + $urandom % 20; fire = 1; end
            drive();
        end
        if (card) card_cyc = cyc;
        if (cyc > 100 && !dut.cv_l && (dut.pip_l || dut.card_l)) leak++;       // (clocks: they'd change the other layouts' pictures)
        if (X230 && vc == 243 && hc == 0) begin xen_f[(frames + 1) % 8] = $urandom % 4 != 0; end
        if (X230 && vc == 192 && hc == 0) sw_at = 192 + $urandom % 52;                      // (a game's swap: in the vertical blank, before the lines above are sent)
        if (X230 && vc == sw_at && hc == 7) begin
            if (flip > 0 && frames % flip == 0) begin swap <= !swap; since_sw = 0; end else since_sw++;
            sw_f[(frames + 1) % 8] = flip > 0 && frames % flip == 0 ? !swap : swap; ssw_f[(frames + 1) % 8] = since_sw;
        end
        if (X230 && (vc >= 244 || vc >= 192 && vc < 211) && hc >= 3000 && hc < 3512 && xen_f[(frames + (vc >= 244)) % 8]) begin
            px_valid <= !hc[0]; px_eng <= 1'b0; px_line <= vc >= 244 ? vc - 7 : vc; px_x <= ((hc - 3000) >> 1) & 255;
            px_rgb <= pxh(frames + (vc >= 244), 0, vc >= 244 ? vc - 263 : vc, ((hc - 3000) >> 1) & 255);
        end
        if (vc < 192 && hc >= 3000 && hc < 4024) begin
            px_valid <= !hc[0]; px_eng <= (hc >= 3512) ^ vc[1]; px_line <= vc; px_x <= ((hc - 3000) >> 1) & 255;
            px_rgb <= pxh(frames, (hc >= 3512) ^ vc[1], vc, ((hc - 3000) >> 1) & 255);
        end
        // the marks' picture, drawn anew as the firmware does, two frames after setup starts (DS lines 0-5): nothing else may write there
        if (card && since == 2 && vc * 4260 + hc < 24576) begin
            i = vc * 4260 + hc; mk[i] = {16'(pxh(frames, 2, i, 0)), 16'(pxh(frames, 3, i, 0))}; mem[i] <= mk[i];
        end
        sum <= {sum[30:0], sum[31]} ^ {4'd0, rgb, de, hs, vs, skip};
        w_ack <= 0; r_ack <= 0; r_rvalid <= 0;
        if (w_req && !w_ack) begin if (wait_w == 0) begin w_ack <= 1; mem[w_addr[16:0]] <= w_data; wait_w = $urandom % 8; end else wait_w = wait_w - 1; end
        if (left != 0) begin if ($urandom % 4 != 0) begin r_rvalid <= 1; r_rdata <= mem[ra[16:0]]; ra = ra + 1; left = left - 1; end end
        else if (r_req && !r_ack) begin if (wait_r == 0) begin r_ack <= 1; ra = r_addr; left = 4; wait_r = $urandom % 20; end else wait_r = wait_r - 1; end
    end
    // as core_top_ds drives nds_video
    task drive();
        if (X230 && withs == 0) begin shown = 0; card = 0; mark = 0; end                  // (Fill Screen is on: no small screen, no marks)
        dbl <= canv; pip <= card ? mark : canv && shown && al != 4; pos <= card || !shown ? 3'd3 : place; alpha <= al[1:0];
        if (canv) lay_in <= card || big ? 2'd2 : 2'd1;
        mid <= X230 && canv && !card && midon;                              // (core_top_ds cv230: not with the marks)
        cn++; cf[cn % 64] = {X230 && canv && !card && midon, canv, card, card ? mark : canv && shown && al != 4, card || !shown ? 3'd3 : place, card || !shown ? 3'd0 : al}; ct[cn % 64] = cyc;
    endtask
    reg [15:0] under_q = 0;
    always @(posedge clk) begin under_q <= under; if (under != under_q) $display("LATE: DS frame %0d line %0d half %0d, small row %0d, ready %0d, card %0d, %0d frames after a change", frames, vc, dut.h, dut.orow, dut.ready_line, dut.card_l, since); end
    // ---------------- the scaler ----------------
    reg samp = 0, de_p = 0;
    integer fr_vs = -1, row = -1, col = 0, vs_cyc = 0, vs_vc = 0, vs_canv = 0, hs_n = 0, wbad = 0, w0 = 0, de_end = 0;
    reg was_hid = 0;                        // the canvas before showed the large screen alone
    reg [23:0] img [0:577][0:511];
    always @(posedge clk) begin
        samp <= dut.ph2;
        if (samp && !reset) begin
            if (vs) begin
                if (fr_vs >= 0) begin
                    ivals++; if ((row + 1) % 2 != 0) begin odd_n++; if (odd_n < 8) $display("ODD interval from DS frame %0d: %0d DE lines (canvas %0d, pos %0d)", fr_vs, row + 1, canv, pos); end
                    // a canvas, and the layout on ever since: whole, whatever changed
                    if (canv && vs_canv == canv_n) begin
                        if (row + 1 != H) begin len_bad++; if (len_bad < 8) $display("LEN from DS frame %0d: %0d DE lines", fr_vs, row + 1); end
                        if (cyc - vs_cyc > 290 * 4260) if (vs_vc < 10 && vc > 200 && vc < 240) long_n++; else begin slow++; if (slow < 8) $display("SLOW from DS frame %0d line %0d: %0d DS lines to the next VS", fr_vs, vs_vc, (cyc - vs_cyc) / 4260); end
                        if (hs_n > hs_max) hs_max = hs_n;
                        if (NOLEAD && hs_n != row + 1) begin hs_bad++; if (hs_bad < 4) $display("HS from DS frame %0d: %0d HS for %0d DE lines", fr_vs, hs_n, row + 1); end
                        check();
                    end else was_hid = 0;
                end
                vs_cyc = cyc; vs_vc = vc; fr_vs = frames; vs_canv = canv && frames > canv_f ? canv_n : -1; row = -1; hs_n = 0; wbad = 0; w0 = de_end;
            end
            if (hs) hs_n++;
            if (de && !skip) begin
                if (!de_p) begin row++; col = 0; end
                if (row < 578 && col < 512) img[row][col] = rgb;
                col++;
            end
            if (!de && de_p && (col != 512 || rgb[23:13] != 5)) wbad++;
            if (!de && de_p) de_end = cyc;
            de_p = de;
        end
    end
    function automatic [7:0] ex(input [5:0] v, input bit five); return {v, five ? v[4:3] : v[5:4]}; endfunction
    // the pixels of the canvas that aren't those of setting q (nos: without its small screen); stops at the first unless all
    function automatic integer diff(input [9:0] q, input bit nos, input bit all);
        integer r, c, y, my, sy, x0, fl, sf, k, n; bit m, top, in, cd, pp, el, es; reg [2:0] ps; reg [17:0] l, p, s, o; reg [15:0] w; reg [23:0] want;
        cd = q[7]; pp = q[6] && !nos; ps = q[5:3]; m = ps % 4 == 3 || q[9]; top = ps > 3 && ps != 7; n = 0;
        x0 = ps == 0 || ps == 6 || ps == 7 ? 256 : ps % 4 == 1 ? 128 : 0;
        my = m ? 38 : top ? 76 : 0; sy = ps % 4 == 3 ? 134 : top ? 0 : 268;
        fl = m || top ? fr_vs + 1 : fr_vs; sf = q[9] && sy == 268 ? fr_vs + 1 : fr_vs; el = lay_f[fl % 8]; es = lay_f[sf % 8];   // POWCNT1 bit 15 clear: engine B on top
        if ((m ? 246 : top ? 227 : 2) != vs_vc) return 512 * H;
        for (r = 0; r < H; r++) for (c = 0; c < 512; c++) begin
            y = r - L; l = y >= my && y < my + 384 ? pxh(fl, (el ? 0 : 1) ^ (X230 && sw_f[fl % 8]), (y - my) / 2, c / 2) : 18'd0;
            // (the lines above come before DS line 0, where the engine of a screen chosen in the frame before takes over)
            if (X230 && y >= 0 && y < 460 && (y < my && y >= my - 38 || y >= my + 384 && y < my + 422) && xen_f[fl % 8] && ((y < my ? lay_f[fr_vs % 8] : el) ^ sw_f[fl % 8]) && (flip == 0 || ssw_f[fl % 8] > (y < my ? 7 : 6))) l = pxh(fl, 0, (y - my + 76) / 2 - 38, c / 2);

            in = 0; k = 0; w = 0;
            if (cd) begin
                if (pp && y >= my && y < my + 384) begin w = mk[((y - my) / 2) * 128 + c / 4][(c / 2) % 2 * 16 +: 16]; in = w[5]; end
            end else if (pp && y >= sy && y < sy + 192 && c >= x0 && c < x0 + 256) begin
                p = pxh(sf, (es ? 1 : 0) ^ (X230 && sw_f[sf % 8]), y - sy, c - x0); w = {p[5:1], p[11:6], p[17:13]}; in = 1; k = q[1:0];
            end
            s = {w[4:0], w[4], w[10:5], w[15:11], w[15]};
            for (int j = 0; j < 18; j += 6) o[j +: 6] = in ? (s[j +: 6] * (4 - k) + l[j +: 6] * k) / 4 : l[j +: 6];
            want = y < 0 || y > 459 ? 24'd0 : {ex(o[5:0], in), ex(o[11:6], 0), ex(o[17:12], in)};
            if (img[r][c] !== want) begin
                n++; if (!all) return n;
                if (errs < 10) $display("ERROR frame %0d line %0d pos %0d alpha %0d card %0d small %0d row %0d col %0d: %h want %h", fr_vs, vs_vc, ps, q[2:0], cd, pp, r, c, img[r][c], want); errs++;
            end
        end
        return n;
    endfunction
    task check();
        integer j, n, c; reg [9:0] q; bit ok, nos;
        if (wbad != 0) per_bad++;
        ok = 0; nos = 0; q = 0;
        if (row + 1 == H) begin
            for (j = cn; !ok && j > cn - 60 && j > 0; j--) begin
                if (ct[j % 64] <= vs_cyc && cf[j % 64][8]) begin q = cf[j % 64]; ok = diff(q, 0, 0) == 0; end
                if (ct[j % 64] <= w0) break;
            end
            if (!ok) for (j = cn; !ok && j > cn - 60 && j > 0; j--) begin    // (after the marks, once)
                if (ct[j % 64] <= vs_cyc && cf[j % 64][8:6] == 3'b101 && (cf[j % 64][5] || cf[j % 64][4:3] == 3) && vs_cyc - card_cyc < 280 * 4260) begin q = cf[j % 64]; ok = diff(q, 1, 0) == 0; nos = ok; end
                if (ct[j % 64] <= w0) break;
            end
            if (!ok) begin                                                   // against the setting in force at its VS
                for (j = cn; j > 1 && ct[j % 64] > vs_cyc; j--); q = cf[j % 64]; n = diff(q, 0, 1); pix_bad += n;
                if (errs < 40) $display("CANVAS from DS frame %0d line %0d: %0d pixels wrong, %0d frames after a change", fr_vs, vs_vc, n, since);
            end
        end
        seen++; if (X230 && ok) if (xen_f[(fr_vs + 1) % 8] && (lay_f[(fr_vs + 1) % 8] ^ sw_f[(fr_vs + 1) % 8]) && (flip == 0 || ssw_f[(fr_vs + 1) % 8] > 7)) x_seen++; else x_none++;
        if (ok) begin
            c = q[5:3] * 10 + q[2:0] * 2 + lay_f[fr_vs % 8];
            if (q[9] && q[6]) psm[q[5:3]]++;
            if (q[7]) cards += q[6]; else if (nos) noshow++; else if (!q[6] && !q[2]) hid[lay_f[fr_vs % 8]]++;
            else begin
                if (was_hid) chk[c]++; else moved[q[5:3]]++;
                if (dump != "" && was_hid && chk[c] == 1 && !lay_f[fr_vs % 8]) ppm($sformatf("pos%0d_a%0d", q[5:3], q[2:0]));
            end
            if (dump != "" && !q[7] && !q[6] && !q[2] && hid[0] == 1) ppm("hidden");
        end
        was_hid = ok && !q[7] && !q[6] && !q[2];
    endtask
    task ppm(input string nm); integer fd, r, c; fd = $fopen({dump, "/", nm, ".ppm"}, "wb"); $fwrite(fd, "P6\n512 460\n255\n");
        for (r = L; r < 460 + L; r++) for (c = 0; c < 512; c++) $fwrite(fd, "%c%c%c", img[r][c][23:16], img[r][c][15:8], img[r][c][7:0]); $fclose(fd); endtask
    task count(); integer j; miss = 0;
        for (j = 0; j < 80; j++) if (chk[j] == 0) miss++;
        for (j = 0; j < 8; j++) if (moved[j] == 0) miss++;
    endtask
    task report();
        count();
        if (withs != 0) $display("SMALL with the 230 lines, canvases by place: %0d %0d %0d %0d %0d %0d %0d %0d; marks %0d, settings left %0d", psm[0], psm[1], psm[2], psm[3], psm[4], psm[5], psm[6], psm[7], cards, leak);
        if (X230) $display("X230 %s: %0d canvases, %0d with the extra lines, %0d without; wrong pixels %0d, widths %0d, lengths %0d, late %0d, slow %0d, odd %0d, HS %0d",
            pix_bad == 0 && len_bad == 0 && odd_n == 0 && under == 0 && per_bad == 0 && slow == 0 && hs_bad == 0 && seen > 50 && x_none > 10 && (x_seen > 10 || flip != 0 && flip < 9) ? "PASS" : "FAIL", seen, x_seen, x_none, pix_bad, per_bad, len_bad, under, slow, odd_n, hs_bad); else
        $display("%s: %0d canvases checked, every one while the layout was on (%0d with the marks, %0d + %0d hidden, %0d without the small screen after the marks; %0d of 80 places x transparencies x large screens from hidden and 8 places before not seen), %0d wrong pixels, %0d with a wrong width or slot, %0d of a wrong length, %0d late lines, %0d late canvases (%0d from a bottom to a top place), %0d settings left; %0d canvases without one HS per DE line (at most %0d HS); %0d VS intervals, %0d odd; outputs %h",
            pix_bad == 0 && len_bad == 0 && odd_n == 0 && under == 0 && per_bad == 0 && slow == 0 && leak == 0 && hs_bad == 0 && seen > 50 && cards > 2 && hid[0] > 2 && hid[1] > 2 && miss == 0 ? "PIP PASS" : "PIP FAIL",
            seen, cards, hid[0], hid[1], noshow, miss, pix_bad, per_bad, len_bad, under, slow, long_n, leak, hs_bad, hs_max, ivals, odd_n, sum);
    endtask
endmodule
