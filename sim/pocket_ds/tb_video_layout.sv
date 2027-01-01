`timescale 1ns/1ps
// nds_video's new layouts (docs/results/stacked-layout) seen as the APF scaler sees them: clk_vid = clk_sys / 2 (VID2X), a
// pixel taken at every clk_vid edge whose skip is low while DE is high, a line ended by DE falling (its slot word on the
// next edge), a frame by VS. Every pixel of every checked frame is compared with a model of what the DS drew:
//   mode 0  Large Top Screen    (S21, big21 01): 512 x 576, the top screen doubled, then the bottom one centered (same DS frame)
//   mode 1  Large Bottom Screen (S21, big21 11): the top screen centered (DS frame F), then the bottom one doubled (F + 1)
//   mode 2  stacked rotated right (STK_FLIP, rotation 2): 256 x 384, the previous DS frame turned over (slot 2)
//   mode 3  stacked (slot 0), 4 with Show Screen Gap (slot 7, 474 lines), 5 stacked rotated left (slot 2)
//   mode 6  the top screen alone (slot 1), 7 the bottom one, 8 the top one with Fill Screen (slot 6), 9 rotated left (slot 4)
//   mode a  the bottom screen alone rotated right: the previous DS frame turned over (slot 4)
//   mode b, c  Picture in Picture's canvas, large screen in the middle / at the top (tb_pip.sv has its pixels; here its lines and
//           the switches to and from it)
// NOLEAD (the default here): no line before the picture, so the first DE line after VS is the picture's row 0 and the last
// before the next VS its last row (the DS's 0 and 191), counted apart ("first line", "last line"); no pad line in a steady frame
// (a switch may need one, below); an HS per DE line in every layout but the single ones; VS to the first HS at least 3 clk_vid.
// (Large Bottom to a layout of 256 pixels: the settings change inside its last short line, which goes out as two lines, with
// the lead line or without; the pad line then keeps the interval even.)
// NOLEAD = 0: a black line before and after every picture, as it was.
// Each frame's pixels are a hash of (DS frame, engine, line, x), so the model needs no store. POWCNT1's swap changes between
// frames. Also checked: 512 (256) DE pixels a line, the slot word on every line, the lead and pad lines black, VS every DS
// frame (1,120,380 clocks), no late lines; reported: the shortest line period (the scaler's pixel rate). Frame dumps (PPM)
// of one frame a mode go to the directory given by +dump=DIR.
module tb_video_layout;
    parameter FRAMES = 40;
    parameter bit NOLEAD = 1;
    localparam L = NOLEAD ? 0 : 1, NM = 13;
    reg clk = 0; always #5 clk = !clk;
    reg reset = 1, vid_t = 0;
    reg px_valid = 0, px_eng = 0, line_start = 0, swap = 0;
    reg [1:0] rotation = 0, big21 = 0, lay_in = 0; reg gap = 0, fill = 0, dbl = 0; reg [2:0] place = 0;
    reg [7:0] px_line = 0, px_x = 0;
    reg [17:0] px_rgb = 0;
    reg [8:0] vcount = 0;
    reg w_ack = 0, r_ack = 0, r_rvalid = 0;
    reg [31:0] r_rdata = 0, mem [0:131071];
    wire fp, w_req, w_hot, r_req, de, hs, vs, skip;
    wire [23:0] w_addr, r_addr, rgb;
    wire [31:0] w_data;
    wire [15:0] under;
    wire [1:0] lay;
    nds_video #(.VID2X(1), .S21(1), .STK_FLIP(1), .NOLEAD(NOLEAD)) dut (.clk, .reset, .vid_t, .layout_in(lay_in), .rotation, .gap, .dbl_in(dbl), .pip(dbl), .pos(place), .alpha(2'd0),
        .card(1'b0), .fill, .big21, .touch(1'b0), .mic(1'b0), .pen(1'b0), .cur_x(8'd0), .cur_y(8'd0), .cur_col(3'd0),
        .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .line_start, .vcount, .swap, .frame_pulse(fp), .w_req, .w_addr, .w_data, .w_ack, .w_hot,
        .r_req, .r_addr, .r_ack, .r_rvalid, .r_rdata, .underruns(under), .layout(lay), .rgb, .de, .hs, .vs, .skip);
    integer cyc = 0, hc = 0, vc = 262, frames = 0, left = 0, wait_r = 0, wait_w = 0, mode = 0, mode_from = 0, i, errs = 0;
    reg [23:0] ra;
    reg swap_f [0:1023];
    // POWCNT1 bit 15 as each DS line drew (the bit at the line's first pixel: a write in line n routes line n on, hwref swapline)
    reg swl [0:1023][0:191];
    integer swl_on = 0, sw_at = 300, swaps = 0;     // the game swaps its screens at a random DS line, half the frames (+noswl: only between frames, at line 230)
    reg nsw;
    integer mode_f [0:1023], nfr;
    // the settings of a mode (as core_top_ds gives them) and its picture's lines, width, slot
    task set_mode(input integer m);
        big21 <= m == 0 ? 2'b01 : m == 1 ? 2'b11 : 2'b00; rotation <= m == 2 || m == 10 ? 2'd2 : m == 5 || m == 9 ? 2'd1 : 2'd0;
        gap <= m == 4; fill <= m == 8; dbl <= m >= 11; place <= m == 11 ? 3'd3 : 3'd5; lay_in <= m <= 5 ? 2'd0 : m == 7 || m == 10 ? 2'd2 : 2'd1;
    endtask
    function automatic integer m_rows(input integer m); return m <= 1 ? 576 : m == 4 ? 474 : m <= 5 ? 384 : m <= 10 ? 192 : 460; endfunction
    function automatic integer m_wid(input integer m); return m <= 1 || m >= 11 ? 512 : 256; endfunction
    function automatic integer m_slot(input integer m); return m <= 1 ? 3 : m == 2 || m == 5 ? 2 : m == 3 ? 0 : m == 4 ? 7 : m <= 7 ? 1 : m == 8 ? 6 : m <= 10 ? 4 : 5; endfunction
    function automatic integer dig(input byte c); return c >= "a" ? c - "a" + 10 : c - "0"; endfunction
    string dump, seq;
    integer sq_i = 0, sq_next = 0, odd_n = 0, ivals = 0;
    integer vph = 0, slow = 0, pos;           // +ph=N: clk_vid's phase against the DS lines (0..3); +slow: gpu2d's own pace
    // the DS frame's pixel
    function automatic [17:0] pxh(input integer f, input integer e, input integer l, input integer x);
        reg [31:0] h; h = f * 32'h9E3779B1 ^ e * 32'h85EBCA77 ^ l * 32'hC2B2AE3D ^ x * 32'h27D4EB2F; h = h ^ (h >> 15); h = h * 32'h2C1B3C6D; return h[17:0] ^ h[31:14];
    endfunction
    function automatic [23:0] live24(input [17:0] p); return {p[5:0], p[5:4], p[11:6], p[11:10], p[17:12], p[17:16]}; endfunction
    function automatic [23:0] sd24(input [17:0] p); reg [15:0] c; c = {p[5:1], p[11:6], p[17:13]}; return {c[15:11], c[15:13], c[10:5], c[10:9], c[4:0], c[4:2]}; endfunction
    // a screen's engine in DS frame f: the top screen is engine A (0) with POWCNT1 bit 15 set
    function automatic integer eng(input integer f, input integer l, input bit bottom); return (swl[f % 1024][l] ? 0 : 1) ^ (bottom ? 1 : 0); endfunction
    initial begin for (i = 0; i < 131072; i++) mem[i] = $urandom; for (i = 0; i < 1024; i++) begin swap_f[i] = 0; mode_f[i] = -1; end
        if (!$value$plusargs("frames=%d", nfr)) nfr = FRAMES;
        if (!$value$plusargs("dump=%s", dump)) dump = ""; if (!$value$plusargs("seq=%s", seq)) seq = ""; if (!$value$plusargs("ph=%d", vph)) vph = 0; slow = $test$plusargs("slow"); swl_on = !$test$plusargs("noswl"); end
    always @(posedge clk) begin
        cyc <= cyc + 1; vid_t <= ((cyc + vph) >> 1) & 1;        // clk_vid = clk_sys / 2
        if (cyc == 20) reset <= 0;
        line_start <= 0; px_valid <= 0;
        hc = hc == 4259 ? 0 : hc + 1;
        if (hc == 0) begin
            vc = vc == 262 ? 0 : vc + 1;
            if (vc == 0) begin
                frames++;
                if (frames == nfr) begin report(); $finish; end
                mode_f[frames % 1024] = mode;
            end
            // the settings between frames (taken at DS line 0); POWCNT1 bit 15 too, so a whole frame has one
            if (vc == 230) begin
                if (seq == "" && frames % 8 == 7) begin mode = (mode + 1) % 3; mode_from = frames + 1; end
                // +seq=DIGITS: the modes in turn (3: stacked, Screen Mode Default), held 5 and 6 frames by turns so the
                // switches land on both frame parities (the SELECT + L/R swaps and entering/leaving Focused Screen)
                if (seq != "" && frames >= sq_next) begin mode = dig(seq[sq_i % seq.len()]); sq_i++; sq_next = frames + 5 + sq_i % 2; mode_from = frames + 1; end
                set_mode(mode);
                swap <= $urandom;
            end
            if (vc == 231) swap_f[(frames + 1) % 1024] = swap;
            nsw = swap;
            if (swl_on && vc == 0) sw_at = $urandom % 263;
            if (swl_on && vc == sw_at && vc != 230 && $urandom % 2) begin nsw = !swap; swap <= nsw; swaps++; end
            if (vc < 192) swl[frames % 1024][vc] = nsw;
            line_start <= 1; vcount <= vc;
        end
        // both engines' lines, one after the other as gpu2d draws them (one job a line); which engine's comes first
        // alternates every two lines (STK_FLIP's writer copies one screen's line while the other's waits: both orders)
        // (+slow: line n from its HBlank, clock 3,216, a pixel every 8 clocks: the last in line n + 1 at 3,207, as gpu2d's slowest)
        pos = vc < 193 && hc >= 3216 ? hc - 3216 : vc > 0 && vc < 193 && hc < 3216 ? hc + 1044 : 9999;
        if (slow && pos < 4096 && (hc >= 3216 ? vc < 192 : 1)) begin
            px_valid <= pos[2:0] == 0; px_eng <= pos[11] ^ ((hc >= 3216 ? vc : vc - 1) & 2) != 0; px_line <= hc >= 3216 ? vc : vc - 1; px_x <= pos[10:3];
            px_rgb <= pxh(hc >= 3216 || vc != 0 ? frames : frames - 1, pos[11] ^ ((hc >= 3216 ? vc : vc - 1) & 2) != 0, hc >= 3216 ? vc : vc - 1, pos[10:3]);
        end
        if (!slow && vc < 192 && hc >= 3000 && hc < 4024) begin
            px_valid <= !hc[0]; px_eng <= (hc >= 3512) ^ vc[1]; px_line <= vc; px_x <= ((hc - 3000) >> 1) & 255;
            px_rgb <= pxh(frames, (hc >= 3512) ^ vc[1], vc, ((hc - 3000) >> 1) & 255);
        end
        w_ack <= 0; r_ack <= 0; r_rvalid <= 0;
        if (w_req && !w_ack) begin if (wait_w == 0) begin w_ack <= 1; mem[w_addr[16:0]] <= w_data; wait_w = $urandom % 8; end else wait_w = wait_w - 1; end
        if (left != 0) begin if ($urandom % 4 != 0) begin r_rvalid <= 1; r_rdata <= mem[ra[16:0]]; ra = ra + 1; left = left - 1; end end
        else if (r_req && !r_ack) begin if (wait_r == 0) begin r_ack <= 1; ra = r_addr; left = 4; wait_r = $urandom % 20; end else wait_r = wait_r - 1; end
    end

    // ---------------- the scaler ----------------
    reg samp = 0, de_p = 0;
    integer fr_vs = -1, row = -1, col = 0, f_ds = 0, f_mode = -1, vs_cyc = 0, period = 0, ln_cyc = 0, min_ln = 1 << 30, checked [0:NM-1], bad_lines = 0;
    integer fmin = 1 << 30, slot_bad = 0, period_bad = 0, frames_seen = 0, pix_bad = 0, dumped [0:NM-1];
    // the frame's tail: clocks from its last DE line's end to the next VS (stacked's: 6.6 DS lines; Large Top's at 1,544
    // clocks a short line was 712, its first line flickering on the Pocket; Large Bottom's VS follows its pad line)
    integer de_end = 0, tail = 0, tail_min [0:NM-1];
    reg [23:0] img [0:577][0:511];
    // +log: one line per output frame of what the scaler sees around its start (the maintainer: Large Top's first line flickers):
    // VS against DS line 2's start, VS to the first HS / DE, DE lines, the first line's pixels, the slot word's edge after
    // it, a hash of every control edge (offset from VS, de, hs, vs, skip, rgb outside DE), skip edges outside DE, rgb
    // during VS, rows 1 and 2 (line 0's two copies) equal, line 0's last write to the live RAM against its first read
    integer hs_top [0:NM-1], hs_n = 0, hs_pre = 0, lead_sk = 0, st_hs [0:NM-1], st_de [0:NM-1], st_pre [0:NM-1], st_sk [0:NM-1], st_bad = 0, hs_bad = 0;
    initial for (i = 0; i < NM; i++) begin st_hs[i] = -1; st_de[i] = -1; st_pre[i] = -1; st_sk[i] = -1; hs_top[i] = 0; end
    integer lg = 0, ds2_cyc = 0, vs2hs = -1, vs2de = -1, w_first = -1, slot_e = -1, sk_out = 0, rgb_vs = 0, l0w = 0, l0r = -1, prev_vs = 0;
    reg [31:0] chash = 0;
    initial lg = $test$plusargs("log");
    always @(posedge clk) begin
        if (line_start && vcount == 2) ds2_cyc = cyc;
        if (dut.px_valid && dut.px_eng == dut.live_eng && dut.px_line == 0) l0w = cyc;
    end
    integer line_w [0:577], slot_w [0:577], first_bad = 0, last_bad = 0, pads = 0, sw_pads = 0, hs3 = 0, w;     // (hs3: a first HS under 3 clk_vid after VS)
    initial for (i = 0; i < NM; i++) begin checked[i] = 0; dumped[i] = 0; tail_min[i] = 1 << 30; end
    always @(posedge clk) begin
        samp <= dut.ph2;
        if (samp && !reset) begin
            if (vs) begin
                period = cyc - vs_cyc; tail = cyc - de_end;
                if (fr_vs >= 0) check_frame();
                // every VS-to-VS interval, layout switches included, an even number of DE lines (openfpga-PlayStation EVEN_LINES: an
                // odd one leaves the scaler with part of a top row unwritten, until another odd one: the maintainer, Large Top's first
                // line flickering after a switch, gone after another)
                if (fr_vs >= 0) begin ivals++; if ((row + 1) % 2 != 0) begin odd_n++; if (odd_n < 12) $display("ODD: the interval from the VS in DS frame %0d (mode %0d -> %0d): %0d DE lines", fr_vs, mode_f[fr_vs % 1024], mode_f[(fr_vs + 1) % 1024], row + 1); end end
                if (fr_vs >= 0 && vs2hs >= 0 && vs2hs < 6) hs3++;
                if (lg && fr_vs >= 0) $display("FSTART mode %0d ds %0d: HS %0d for %0d DE lines, HS before the first picture line %0d, skip edges from VS to the lead line's end %0d",
                    f_mode, fr_vs, hs_n, row + 1, hs_pre, lead_sk);
                if (lg && fr_vs >= 0) $display("FRAME mode %0d ds %0d: vs-ds2 %0d vs2hs %0d vs2de %0d de_lines %0d w0 %0d slot_edge %0d ctl %h skip_outside_de %0d rgb_at_vs %0d row1==row2 %0d l0_write_to_read %0d tail %0d",
                    f_mode, fr_vs, prev_vs, vs2hs, vs2de, row + 1, w_first, slot_e, chash, sk_out, rgb_vs, row >= 2 && img[1] == img[2], l0r, tail);
                prev_vs = cyc - ds2_cyc; hs_n = 0; hs_pre = 0; lead_sk = 0; vs2hs = -1; vs2de = -1; w_first = -1; slot_e = -1; sk_out = 0; rgb_vs = rgb; l0r = -1; chash = 0;
                vs_cyc = cyc; fr_vs = frames; f_mode = mode_f[frames % 1024]; row = -1; fmin = 1 << 30;
            end
            begin
                chash = (chash ^ {cyc - vs_cyc, de, hs, vs, skip, !de && rgb != 0}) * 32'h01000193;
                if (hs && vs2hs < 0) vs2hs = cyc - vs_cyc;
                if (skip && row <= 0 && !(row == 0 && !de && !de_p)) lead_sk++;
                if (de && vs2de < 0) vs2de = cyc - vs_cyc;
                if (skip && !de) sk_out++;
                if (de && !skip && !de_p && row == 0 && l0r < 0) l0r = cyc - l0w;     // (line 0's first copy: since its last live write)
                if (!de && de_p && row == 0) w_first = col;
                if (!de && row == 0 && rgb != 0) slot_e = slot_e < 0 ? 1 : slot_e + 1;     // (the lead line's slot word: edges it's on)
            end
            if (hs) begin hs_n++; if (row <= 0) hs_pre++; end
            if (de && !skip) begin
                if (!de_p) begin row = row + 1; col = 0; if (row > 0 && cyc - ln_cyc < fmin) fmin = cyc - ln_cyc; ln_cyc = cyc; if (dut.pad_now) begin
                    if (mode_f[frames % 1024] == mode_f[(frames + 1023) % 1024]) pads++; else sw_pads++;
                    if (NOLEAD && lg) $display("PAD: DS frame %0d line %0d, the interval's line %0d (mode %0d -> %0d)", frames, vc, row, mode_f[(frames + 1023) % 1024], mode_f[frames % 1024]); end
                end
                if (row >= 0 && row < 578 && col < 512) img[row][col] = rgb;
                col = col + 1;
            end
            if (!de && de_p) begin
                // the slot word, on the edge after DE
                if (row >= 0 && row < 578) begin slot_w[row] = rgb[23:13]; line_w[row] = col; end
                de_end = cyc;
            end
            if (de) de_p = 1; else de_p = 0;
        end
    end
    // the picture's pixel (row r, column c) of the frame whose VS came in DS frame fr_vs
    function automatic [23:0] top24(input integer f, input integer l, input integer x, input bit live); return live ? live24(pxh(f, eng(f, l, 0), l, x)) : sd24(pxh(f, eng(f, l, 0), l, x)); endfunction
    function automatic [23:0] bot24(input integer f, input integer l, input integer x, input bit live); return live ? live24(pxh(f, eng(f, l, 1), l, x)) : sd24(pxh(f, eng(f, l, 1), l, x)); endfunction
    function automatic [23:0] model(input integer r, input integer c);
        bit mid; mid = c >= 128 && c < 384;
        case (f_mode)
            0: return r < 384 ? top24(fr_vs, r / 2, c / 2, 1) : mid ? bot24(fr_vs, r - 384, c - 128, 0) : 24'd0;     // Large Top: both screens of one DS frame
            1: return r >= 192 ? bot24(fr_vs + 1, (r - 192) / 2, c / 2, 1) : mid ? top24(fr_vs, r, c - 128, 0) : 24'd0;     // Large Bottom: VS in DS frame fr_vs's blank: its top screen, the bottom of fr_vs + 1
            2: return r < 192 ? bot24(fr_vs - 1, 191 - r, 255 - c, 0) : top24(fr_vs - 1, 383 - r, 255 - c, 0);     // DS frame fr_vs - 1 turned over
            3, 5: return r < 192 ? top24(fr_vs, r, c, 1) : bot24(fr_vs, r - 192, c, 0);
            4: return r < 192 ? top24(fr_vs, r, c, 1) : r >= 282 ? bot24(fr_vs, r - 282, c, 0) : 24'd0;
            6, 8, 9: return top24(fr_vs, r, c, 1);
            7: return bot24(fr_vs, r, c, 1);
            10: return bot24(fr_vs - 1, 191 - r, 255 - c, 0);
            default: return 24'd0;
        endcase
    endfunction
    task check_frame();
        integer r, c, n, e, rows, wid;
        reg [23:0] want;
        // the frame whose VS came in DS frame fr_vs; the settings of that DS frame (mode_f) apply once the mode has run for 2
        if (f_mode < 0) return;
        rows = m_rows(f_mode); wid = m_wid(f_mode); n = 0;
        if (fr_vs < 6 || mode_f[(fr_vs - 1) % 1024] != f_mode || mode_f[(fr_vs - 2) % 1024] != f_mode || mode_f[(fr_vs + 1) % 1024] != f_mode) return;
        frames_seen++;
        for (r = 0; r < rows + 2 * L && r <= row; r++) begin
            if (slot_w[r] != m_slot(f_mode)) slot_bad++;
            if (line_w[r] != wid) bad_lines++;
        end
        if (period != 1120380) period_bad++;
        if (tail < tail_min[f_mode]) tail_min[f_mode] = tail;
        if (row + 1 != rows + 2 * L) begin if (errs < 10) $display("ERROR mode %0d frame %0d: %0d DE lines, want %0d", f_mode, fr_vs, row + 1, rows + 2 * L); errs++; end
        if (f_mode < 11) for (r = -L; r < rows + L; r++) begin
            n = 0;
            for (c = 0; c < wid; c++) begin
                want = r < 0 || r >= rows ? 24'd0 : model(r, c);
                if (img[r + L][c] !== want) begin n++; if (errs < 10) $display("ERROR mode %0d frame %0d picture row %0d col %0d: %h want %h", f_mode, fr_vs, r, c, img[r + L][c], want); errs++; end
            end
            pix_bad += n;
        end
        // the first DE line after VS and the last one before the next, whatever their count: the picture's first row and its last
        if (f_mode < 11 && row >= 0) begin
            n = 0; e = 0;
            for (c = 0; c < wid; c++) begin if (img[0][c] !== model(0, c)) n++; if (img[row < 578 ? row : 577][c] !== model(rows - 1, c)) e++; end
            if (n != 0) first_bad++; if (e != 0) last_bad++;
        end
        checked[f_mode]++;
        // the 2:1 frames: one HS per DE line (agg23's APF notes: a frame's HS count is its height), and Large Top's frame start
        // as Large Bottom's (same slot): VS to HS and to DE, the HS edges up to the first picture line, no skip edges from VS
        // to the lead line's end (NDSPlay060b: Large Top's first line still flickered; Large Bottom's start is clean)
        if (hs_n > hs_top[f_mode]) hs_top[f_mode] = hs_n;
        if (f_mode != 0 && f_mode != 1 && (f_mode <= 5 || NOLEAD && f_mode > 10) && hs_n != row + 1) begin hs_bad++; if (errs < 10) $display("ERROR mode %0d frame %0d: %0d HS for %0d DE lines", f_mode, fr_vs, hs_n, row + 1); end
        if (f_mode < 2) begin
            if (hs_n != row + 1) begin hs_bad++; if (errs < 10) $display("ERROR mode %0d frame %0d: %0d HS for %0d DE lines", f_mode, fr_vs, hs_n, row + 1); end
            if (st_hs[f_mode] >= 0 && (st_hs[f_mode] != vs2hs || st_de[f_mode] != vs2de || st_pre[f_mode] != hs_pre || st_sk[f_mode] != lead_sk)) st_bad++;
            st_hs[f_mode] = vs2hs; st_de[f_mode] = vs2de; st_pre[f_mode] = hs_pre; st_sk[f_mode] = lead_sk;
        end
        if (f_mode < 2 && fmin < min_ln) min_ln = fmin;     // (the 2:1 frames' shortest line)
        if (dump != "" && dumped[f_mode] == 0) begin dumped[f_mode] = 1; write_ppm(rows + 2 * L, wid); end
    endtask
    task write_ppm(input integer rows, input integer wid);
        integer fd, r, c;
        fd = $fopen($sformatf("%s/mode%0d.ppm", dump, f_mode), "wb");
        $fwrite(fd, "P6\n%0d %0d\n255\n", wid, rows);
        for (r = 0; r < rows; r++) for (c = 0; c < wid; c++) $fwrite(fd, "%c%c%c", img[r][c][23:16], img[r][c][15:8], img[r][c][7:0]);
        $fclose(fd);
    endtask
    task report();
        integer j, all, st; string modes;
        // every layout of the run seen settled at least 3 times (without +seq the first three)
        all = 1; modes = "";
        for (j = 0; j < NM; j++) begin
            modes = {modes, $sformatf(" %0d", checked[j])};
            if (checked[j] < 3 && (seq == "" ? j < 3 : has(j))) all = 0;
        end
        modes = {modes, "; most HS"}; for (j = 0; j < NM; j++) modes = {modes, $sformatf(" %0d", hs_top[j])};
        st = !(checked[0] != 0 && checked[1] != 0) || (st_hs[0] == st_hs[1] || NOLEAD) && st_de[0] == st_de[1] && st_pre[0] == st_pre[1] && st_sk[0] == st_sk[1];
        if (NOLEAD) st = 1;                         // (without the lead line the two start with a line of their own kind, long after VS)
        // (Large Top and rotated right: the last DE line at least 4 DS lines before VS)
        $display("%s: %0d frames checked (by mode%s), %0d wrong pixels, first line not the picture's first row %0d, last line not its last %0d, %0d short/long lines, %0d slot words wrong, %0d frame periods off, %0d late lines; pad lines in steady frames %0d, at switches %0d; VS to HS under 3 clocks %0d; 2:1 frames' shortest line %0d clocks (512 pixels); last DE line to VS, fewest clocks: Large Top %0d, Large Bottom %0d, rotated right %0d; frame start (VS to HS, VS to DE in clk_sys, HS edges to the first picture line, skip edges VS to lead end) Large Top %0d %0d %0d %0d, Large Bottom %0d %0d %0d %0d; frames with HS != DE lines %0d, unsteady starts %0d; in-game swaps at random lines %0d; VS intervals %0d, odd %0d",
                 errs == 0 && under == 0 && all && bad_lines == 0 && slot_bad == 0 && period_bad == 0 && hs3 == 0 && (!NOLEAD || first_bad == 0 && last_bad == 0 && pads == 0) &&
                 tail_min[0] >= 4 * 4260 && tail_min[2] >= 4 * 4260 && hs_bad == 0 && st_bad == 0 && odd_n == 0 && st ? "LAYOUT PASS" : "LAYOUT FAIL",
                 frames_seen, modes, pix_bad, first_bad, last_bad, bad_lines, slot_bad, period_bad, under, pads, sw_pads, hs3, min_ln, tail_min[0], tail_min[1], tail_min[2],
                 st_hs[0], st_de[0], st_pre[0], st_sk[0], st_hs[1], st_de[1], st_pre[1], st_sk[1], hs_bad, st_bad, swaps, ivals, odd_n);
    endtask
    function automatic bit has(input integer m); has = 0; for (int q = 0; q < seq.len(); q++) if (dig(seq[q]) == m) has = 1; endfunction
endmodule
