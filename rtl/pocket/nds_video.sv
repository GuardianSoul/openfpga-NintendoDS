// SPDX-License-Identifier: MIT
// DS screens to the APF scaler for the DS core (docs/phase2-integration.md,
// "Video"), on clk_sys (67.03 MHz). Phase 1's nds_screens with the test
// pattern replaced by the 2D engine's pixel stream.
//
// The 2D engine draws line n of both engines from the HBlank of DS line n,
// for up to one DS line (rtl/ds/nds_disp.sv), so line n is complete by the
// HBlank of line n+1. Every layout's frame starts at DS line 2 with VS, an
// HS four pixel clocks later and one black lead line (the APF scaler drops
// the first DE line after VS); the live screen's line m goes out during DS
// line m+3, from a four-line buffer. A black pad line ends every frame:
// the scaler needs an even number of DE lines per frame (openfpga-PlayStation
// EVEN_LINES: with an odd count it leaves part of a top row unwritten, the
// old red line and the random first-line pixels on #217), and the lead line
// plus 384 or 192 is odd.
// Layouts (SELECT+R, docs/archive/plan.md "Controls and screen layouts"):
//   stacked (default), scaler slot 0, 256 x 384: the top screen goes out live
//     (DS lines 3-194). The bottom screen's lines are written to SDRAM
//     (BUF_W, 128 words per line) when they are complete and sent from there
//     during the vertical blank: 192 short lines of 1,400 clocks (350 pixel
//     clocks) from DS line 195, then the pad line, ending inside DS line 259. A two-line ring is
//     fetched one line ahead with 16-byte reads.
//     Core Setting "Screen Mode" = Show Screen Gap (gap; unrotated only: APF has 8 scaler slots), slot 7, 256 x 474: 90 black lines
//     (about the DS's hinge) go out between the screens, before the bottom screen's. The 283 lines after the top
//     screen then are 1,052 clocks each (263 pixel clocks: HS, 3 clocks, 256 pixels, the slot word, 2 clocks; APF
//     asks for 1 clock either side of DE), ending 544 clocks before the next frame's VS in DS line 2.
//   top only / bottom only, slot 1, 256 x 192: that screen alone, live.
// The top screen is engine A if POWCNT1 bit 15 is set, else engine B
// (taken at DS line 0). In touch mode the cursor is drawn into the bottom
// screen's pixels as they arrive.
// Output: one pixel per four clk_sys (clk_vid = clk_sys / 4, same PLL): the
// outputs change once every four clocks, on the clk_sys edge midway between
// two clk_vid edges (vid_t, a clk_vid toggle, sampled here: it changes on the
// first clk_sys edge after a clk_vid edge, so the outputs change on the
// second), so core_top_ds's clk_vid output registers take each value two
// clk_sys clocks after it changes and two before the next (scripts/
// build_ds.sh: a 2-clock setup window and no same-edge hold race; #578's
// -0.573 ns hold on rgb[4] -> o_rgb[4] came from the free-running phase).
// HS is one pixel clock at each line start; DE covers 256 pixels; RGB is zero outside DE except the pixel clock after DE falls,
// which carries the APF "set scaler slot" word (RGB[23:13] = slot).
`default_nettype none
module nds_video #(parameter [23:0] BUF_W = 24'h38_0000) (
    input wire clk, reset,
    input wire vid_t,                       // toggles on every clk_vid edge (the output phase)
    input wire [1:0] layout_in,
    input wire [1:0] rotation,              // Core Setting "Screen Mode" Rotate CW/CCW: 0 off, 1 left, 2 right (scaler slots 2/3
                                            // stacked, 4/5 one screen: package.py's rotated video.json modes)
    input wire gap,                         // Core Setting "Screen Mode" Show Screen Gap: stacked and unrotated only (slot 7)
    input wire dbl_in,                      // Picture in Picture shows its small screen, or setup runs: the doubled 512 x 384 slot 5
    input wire [2:0] pip,                   // nds_controls pip_pos: [2] the small screen shows, [1:0] its corner, clockwise: 0 top
                                            // left, 1 top right, 2 bottom right, 3 bottom left (one screen, unrotated, Fill off)
    input wire card,                        // Touch: Mark Points runs (layout_in 2, dbl_in, no pip of its own): pip 4 shows the
                                            // marks instead, the 256 x 192 picture the firmware draws at BUF_W (sw/scpu/cache.c
                                            // mark_step), over the whole screen and as large, clear where green's low bit is 0
    input wire fill,                        // Core Setting "Aspect Ratio": Fill Screen, single-screen layouts only
                                            // (slot 6, 10:9); stacked and rotated layouts keep their slots
    input wire touch, pen,
    input wire [7:0] cur_x, cur_y,
    input wire [2:0] cur_col,               // Touch Points (the maintainer 2026-12-15): 0 white, 1 cyan (setup), the SNES face colours
                                            // 2 red A, 3 yellow B, 4 blue X, 5 green Y
    // the DS
    input wire px_valid, px_eng,
    input wire [7:0] px_line, px_x,
    input wire [17:0] px_rgb,
    input wire line_start,
    input wire [8:0] vcount,
    input wire swap,                        // POWCNT1 bit 15
    output wire frame_pulse,                // one clock at DS line 0
    // SDRAM: bottom-screen writes (single words) and reads (quads), request held until ack
    output reg w_req = 0,
    output wire [23:0] w_addr,
    output wire [31:0] w_data,
    input wire w_ack,
    output reg w_hot = 0,                   // the bottom screen's writer is behind (core_top VW_HOT; see below)
    output reg r_req = 0,
    output wire [23:0] r_addr,
    input wire r_ack,
    input wire r_rvalid,
    input wire [31:0] r_rdata,
    output reg [15:0] underruns = 0,
    output reg [1:0] layout = 0,
    // video, valid for four clocks each
    output reg [23:0] rgb = 0,
    output reg de = 0, hs = 0, vs = 0
);
    // ---------------- DS raster (from the DS's own line starts) ----------------
    // t, the one clock counter: clk_sys clocks into the output line going out. That is the DS line (0..4259); doubled, its
    // half (0..2129, h: the second); in the stacked layout's vertical blank (obuf) a short line (0..1399, with the gap
    // 0..1051). The three never run at once: obuf starts on a DS line's start and ends before the next frame's lines
    reg [12:0] t = 0;
    reg h = 0, obuf = 0;
    reg [8:0] dl = 0;
    reg top_a = 0;                          // engine A is the top screen at line 0 (NDS_SWAP_LINE0_MUT: the frame's)
    reg [1:0] gen_layout = 0;
    reg gap_g = 0, gap_l = 0;               // the gap for the frame being drawn / going out (as gen_layout / layout)
    // one screen, unrotated, Fill off: 512 x 384, each pixel and line twice (dbl), two output lines per DS line (halves of
    // 2,130 clocks); Picture in Picture puts the other screen, written to SDRAM as the stacked bottom screen is but into two
    // frame buffers (fpar), at 256 x 192 in a corner from the previous frame's buffer (no tearing)
    reg dbl_g = 0, dbl_l = 0, fpar = 0, fpar_l = 0;
    reg [2:0] pip_g = 0, pip_l = 0;
    reg card_g = 0, card_l = 0;
    // one screen rotated right (the maintainer 2026-12-14, option 1): the rotated-left slot 4 with the picture turned over here, from the
    // previous frame in SDRAM (one frame later than live): lines bottom up, pixels right to left; frees slot 5 for PiP
    reg flip_g = 0, flip_l = 0;
    always @(posedge clk) begin
        if (line_start) dl <= vcount;
        if (t_last || (line_start && !obuf)) begin t <= 0; h <= !line_start && !obuf; end
        else if (t != 13'h1FFF) t <= t + 1'b1;
        if (line_start && vcount == 0) begin
            gen_layout <= layout_in; top_a <= swap; gap_g <= gap && layout_in == 0 && rotation == 0;
            dbl_g <= dbl_in && layout_in != 0 && rotation == 0 && !fill;
            flip_g <= layout_in != 0 && rotation == 2'd2;
            pip_g <= layout_in != 0 && rotation == 0 && !fill && pip[2] ? pip : 3'd0;
            fpar <= !fpar; card_g <= card;
        end
        if (line_start && vcount == 2) begin layout <= gen_layout; gap_l <= gap_g; dbl_l <= dbl_g; pip_l <= pip_g; card_l <= card_g; flip_l <= flip_g; fpar_l <= fpar; end
        if (reset) begin t <= 0; h <= 0; dl <= 0; end
    end
    wire t_last = obuf ? t == (gap_l ? 13'd1051 : 13'd1399) : dbl_l && !h && t == 13'd2129;
    wire t_first = t == 0;
    assign frame_pulse = line_start && vcount == 0;

    // ---------------- pixels in ----------------
    // px_eng: 0 engine A, 1 engine B (nds_disp). POWCNT1 bit 15 puts engine A
    // on the upper screen (#72/#87 had the mapping inverted). It applies per
    // scanline, as on the DS (hwref swapline v1: a write in line n routes line
    // n and the lines after it; one in line 0 the whole frame): a line takes
    // the bit as it is at its first pixel (nds_disp draws line n in line n's
    // HBlank, both engines' pixels tagged px_line) and keeps it for that line
    // on both screens (the live one and the SDRAM bottom buffer)
    reg [7:0] sw_line = 8'hFF;              // the line whose bit is held
    reg sw_held = 0;
    wire new_px_line = px_line != sw_line;
`ifdef NDS_SWAP_LINE0_MUT
    wire top_l = top_a;                     // (mutation: the frame's bit, latched at line 0, as before)
`else
    // Each consumer already gates its write with px_valid.
    wire top_l = new_px_line ? swap : sw_held;
`endif
    always @(posedge clk) if (px_valid && new_px_line) begin sw_line <= px_line; sw_held <= swap; end
    wire bot_px = px_eng == top_l;
    wire live_eng = gen_layout == 2'd2 ? top_l : !top_l;     // the engine the live screen shows
    wire wsel = gen_layout == 0 ? bot_px : flip_g ? px_eng == live_eng : pip_g != 0 && px_eng != live_eng;   // the screen written to SDRAM
    // the cursor (2026-11-15): a white cross (arms 5 px) with a 1 px black outline and the
    // centre pixel left transparent; with the pen down the colours swap. The offsets are 9-bit, so
    // the cross stops at the screen's edges (an 8-bit offset wrapped a cursor at x 251-255 onto x 0-4)
    // CURSOR_BEGIN
    // dx, dy: the distance + 6, so the cross and its outline are 0..12, one compare of the high bits for all four widths
    wire [8:0] dx = {1'b0, px_x} + {1'b1, ~cur_x} + 9'd7, dy = {1'b0, px_line} + {1'b1, ~cur_y} + 9'd7;
    wire nx = dx[8:4] == 0, ny = dy[8:4] == 0;
    wire ax0 = nx && dx[3:0] == 4'd6, ay0 = ny && dy[3:0] == 4'd6;
    wire ax1 = nx && dx[3:0] >= 4'd5 && dx[3:0] <= 4'd7, ay1 = ny && dy[3:0] >= 4'd5 && dy[3:0] <= 4'd7;
    wire ax5 = nx && dx[3:0] >= 4'd1 && dx[3:0] <= 4'd11, ay5 = ny && dy[3:0] >= 4'd1 && dy[3:0] <= 4'd11;
    wire ax6 = nx && dx[3:0] <= 4'd12, ay6 = ny && dy[3:0] <= 4'd12;
    wire cur_core = (ay0 && ax5) || (ax0 && ay5);           // the white cross
    wire cur_area = ((ay1 && ax6) || (ax1 && ay6)) && !(ax0 && ay0);     // the cross and its outline, not the centre
    // CURSOR_END
    wire cursor = touch && bot_px && cur_area;
    // px_rgb is {B, G, R}, 6 bits each
    wire [17:0] cur_c = cur_col == 3'd1 ? 18'h3FFC0 : cur_col == 3'd2 ? 18'h0003F : cur_col == 3'd3 ? 18'h00FFF :
                        cur_col == 3'd4 ? 18'h3F400 : cur_col == 3'd5 ? 18'h00FC0 : 18'h3FFFF;
    wire [17:0] pix = cursor ? ((cur_core ^ pen) ? cur_c : 18'h00000) : px_rgb;     // the colour / black

    // live screen: four lines
    reg [17:0] live [0:1023];
    always @(posedge clk) if (px_valid && px_eng == live_eng) live[{px_line[1:0], px_x}] <= pix;

    // ---------------- stacked: bottom screen to SDRAM ----------------
    // two-line stage of RGB565 pairs; a line is written once its x = 255 is in
    reg [31:0] stage [0:255];
    reg [15:0] even_pix = 0;
    wire [15:0] p565 = {pix[5:1], pix[11:6], pix[17:13]};
    reg [7:0] w_line = 0, w_next = 0;
    reg [6:0] wi = 0;
    reg w_busy = 0, w_pend = 0, w_rd = 0;
    reg [31:0] stage_q = 0;
    // a request's address and data are its counters' and the stage RAM's output, held until it's taken
    // (the buffer's base has no bits below the line: no adders)
    assign w_addr = {BUF_W[23:16], BUF_W[15] ^ ((pip_g != 0 || flip_g) && fpar), w_line, wi};
    assign w_data = stage_q;
    always @(posedge clk) begin
        if (px_valid && wsel) begin
            if (!px_x[0]) even_pix <= p565;
            else stage[{px_line[0], px_x[7:1]}] <= {p565, even_pix};
        end
        stage_q <= stage[{w_line[0], wi}];
    end
    always @(posedge clk) begin
        if (w_ack) w_req <= 0;
        if (reset) begin w_busy <= 0; w_pend <= 0; w_req <= 0; end
        else begin
            if ((gen_layout == 0 || (pip_g != 0 && !card_g) || flip_g) && px_valid && wsel && px_x == 8'd255) begin
                if (w_busy) begin w_pend <= 1; w_next <= px_line; end
                else begin w_busy <= 1; w_line <= px_line; wi <= 0; w_rd <= 1; end
            end
            if (w_busy) begin
                if (w_rd) w_rd <= 0;                        // stage_q follows {w_line, wi}
                else if (!w_req) begin
                    w_req <= 1;
                end else if (w_ack) begin
                    if (wi == 7'd127) begin
                        if (w_pend) begin w_pend <= 0; w_line <= w_next; wi <= 0; w_rd <= 1; end
                        else w_busy <= 0;
                    end else begin wi <= wi + 1'b1; w_rd <= 1; end
                end
            end
        end
    end

    // The writer is behind once a later bottom line's pixels arrive, or a second line waits, while a line is still
    // being copied; it stays so until a line ends with none pending. Behind, the line copy is overtaken: the stage holds
    // two lines, so line n + 2's pixels overwrite line n's words not yet copied (core_top VW_HOT: then the 3D ring adds
    // no blocks to the write FIFO and the SDRAM controller runs the chain before waiting ports; Chrono Trigger's menus
    // lost 200-300 words a frame on 8 lines before)
    always @(posedge clk)
        if (reset || !w_busy) w_hot <= 1'b0;
`ifdef VID_HOT_MUT
        else if (w_ack) w_hot <= w_pend;                                   // (mutant: cleared at every word)
`else
        else if (w_ack && wi == 7'd127) w_hot <= w_pend;
`endif
        else if (w_pend || (px_valid && wsel && px_line != w_line)) w_hot <= 1'b1;

    // ---------------- stacked: bottom screen from SDRAM ----------------
    reg [31:0] ring [0:255];
    reg [7:0] f_line = 0, ready_line = 8'hFF;
    reg [4:0] fq = 0;
    reg [1:0] fw = 0;
    reg fetching = 0;
    reg [7:0] k = 0;
    reg [6:0] gl = 0;                       // gap lines left before the bottom screen's
    wire buf_start = obuf && t_first;
    assign r_addr = {BUF_W[23:16], BUF_W[15] ^ (((pip_l != 0 && !card_l) || flip_l) && !fpar_l), f_line, fq, 2'b00};
    // the doubled layout's half lines and Picture in Picture rows (cur: this half line's output line, 511 in DS line
    // 2's second half; q: the next one, whose overlay line is fetched now)
    // (counters, not subtractions: orow is the overlay row this half line shows, frow the next; they step as a half line ends)
    reg [8:0] orow = 0, frow = 0;
    wire pip_bot = pip_l[1], pip_right = pip_l[1] ^ pip_l[0];
    always @(posedge clk)
        // DS line 2's first half has the row before the first in frow: -1, or -193 for the bottom corners
        if (line_start && vcount == 9'd2) frow <= pip_g[1] ? 9'h13F : 9'h1FF;
        else if (line_start || (t_last && !obuf)) begin orow <= frow; frow <= frow + 1'b1; end
    wire [8:0] oy = orow, qy = frow;
    // the marks (card) cover the doubled screen: 384 rows, each of the picture's lines twice, fetched before its first
    wire oy_in = card_l ? oy[8:7] != 2'b11 : !oy[8] && oy[7:6] != 2'b11;
    wire qy_in = card_l ? qy[8:7] != 2'b11 && !qy[0] : !qy[8] && qy[7:6] != 2'b11;
    wire live_line = dl >= 3 && dl <= 194;                   // the output's picture lines
    wire pip_vis = pip_l != 0 && live_line;
    wire pip_fetch = pip_l != 0 && t_first && dl >= 2 && dl <= 194 && (dl != 2 || h) && qy_in;

    // a line's fetch starts: flipped, as DS line v starts (output line v - 2, shown in DS line v + 1, is source line 193 - v);
    // Picture in Picture, the next half line's row; stacked, line 0 before the bottom half starts, then line k + 1 while
    // line k shows
    wire f_go = (flip_l && line_start && vcount >= 9'd2 && vcount <= 9'd193) || pip_fetch ||
                (layout == 0 && line_start && vcount == 9'd194) || (buf_start && gl == 0 && k < 8'd191);
    wire [7:0] f_next = (flip_l ? ~vcount[7:0] : f_line) + (flip_l ? 8'd194 : 8'd1);
    always @(posedge clk) begin
        if (r_ack) r_req <= 0;
        if (r_rvalid) begin
            ring[{f_line[0], fq, fw}] <= r_rdata;
            fw <= fw + 1'b1;
            if (fw == 2'd3) begin
                if (fq == 5'd31) begin fetching <= 0; ready_line <= f_line; end
                else begin fq <= fq + 1'b1; r_req <= 1; end
            end
        end
        if (reset) begin fetching <= 0; r_req <= 0; ready_line <= 8'hFF; end
        else if (f_go) begin f_line <= f_next; fq <= 0; fw <= 0; fetching <= 1; r_req <= 1; end
        // (the stacked and the Picture in Picture fetches ask for lines 0..191 in turn: before the first, -1)
        if (line_start && vcount == 9'd2 && !flip_g) f_line <= 8'hFF;
        if (buf_start && gl == 0 && k != 8'd192 && (fetching || ready_line != k)) underruns <= underruns + 1'b1;
        if (pip_vis && t_first && oy_in && (fetching || ready_line != (card_l ? oy[8:1] : oy[7:0]))) underruns <= underruns + 1'b1;
    end
    always @(posedge clk) begin
        if (reset) begin obuf <= 0; k <= 0; end
        else if (layout == 0 && line_start && vcount == 9'd195) begin obuf <= 1; k <= 0; gl <= gap_l ? 7'd90 : 7'd0; end
        else if (obuf && t_last) begin
            if (gl != 0) gl <= gl - 1'b1;                                  // a gap line
            else if (k == 8'd192) obuf <= 0; else k <= k + 1'b1;           // 192: the pad line
        end
    end

    // ---------------- output (one pixel per four clocks) ----------------
    reg vt_s = 0, vt_d = 0;
    always @(posedge clk) begin vt_s <= vid_t; vt_d <= vt_s; end
    wire ph = vt_s != vt_d;                 // the clock after the one that saw a clk_vid edge
    wire [1:0] m = dl[1:0] + 2'd1;          // the picture line dl - 3's low bits
    // d, the output pixel: one subtraction, from t's pixel clocks, for every kind of line. Wide enough that its top bits
    // are the DE window, so no compares: 256 pixels from clock 400 of a DS line, 240 of a short one (16 with the gap), and
    // doubled 512 from clock 32 of a half line
    wire [10:0] d = t[12:2] - (dbl_l ? 11'd8 : !obuf ? 11'd100 : gap_l ? 11'd4 : 11'd60);
`ifdef NDS_VIDEO_WIN_MUT
    wire win = dbl_l ? !d[9] : d[9:8] == 2'd0;          // (mutant: one window bit dropped)
`else
    wire win = dbl_l ? !d[9] : d[10:8] == 3'd0;
`endif
    // VS on DS line 2, its HS four pixels later (APF: HS at least 3 clocks
    // after VS; on the same clock openfpga-PlayStation saw a stray row above the
    // picture), then one black lead DE line: the APF scaler drops the first
    // DE line after VS (openfpga-PlayStation LEAD_LINE), and without it the top row was
    // lost and a coloured row showed at the top (#65 green, #72/#87 red)
    wire lead_line = dl == 2;
    wire pad_line = layout != 0 && dl == 195;           // single layouts; stacked pads with k == 192
    wire black = (lead_line || pad_line) && !h;         // (doubled: their first halves)
    wire show = obuf || live_line || black;             // this line has DE, and the slot word after it
    wire de0 = show && win;
    wire hs0 = t[12:2] == (lead_line && !h ? 11'd4 : 11'd0) && (obuf || layout != 0 || live_line || lead_line);
    wire vs0 = lead_line && !h && t[12:2] == 0;
    wire slot0 = show && d[7:0] == 0 && d[10:8] == (dbl_l ? 3'd2 : 3'd1);
    wire ov_px = pip_vis && oy_in && (card_l || d[8] == pip_right);      // a Picture in Picture pixel (or the marks')
    reg [31:0] ring_q = 0;
    reg [17:0] live_q = 0;
    reg de1 = 0, hs1 = 0, vs1 = 0, slot1 = 0, buf1 = 0, half1 = 0, lead1 = 0;
    // the scaler slot word's slot: stacked 0, one screen 1; rotated (2026-10-28: all layouts) stacked
    wire one = layout != 0;
    // 2 (left) and 3 (right), one screen 4 (left) and 5 (right); Fill Screen, one screen unrotated: 6 (the maintainer,
    // 2026-11-14: two stacked screens can't fill the Pocket, so stacked stays Original)
    wire [2:0] slot_n = rotation == 2'd1 ? (one ? 3'd4 : 3'd2) : rotation == 2'd2 ? (one ? 3'd4 : 3'd3) :
                        fill && one ? 3'd6 : gap_l && !one ? 3'd7 : dbl_l && one ? 3'd5 : {2'b00, one};
    wire [15:0] c = half1 ? ring_q[31:16] : ring_q[15:0];
    always @(posedge clk) begin
        ring_q <= ring[flip_l ? {!m[0], ~d[7:1]} : {card_l ? oy[1] : dbl_l ? oy[0] : k[0], card_l ? d[8:2] : d[7:1]}];
        live_q <= live[{m, dbl_l ? d[8:1] : d[7:0]}];
        de1 <= de0; hs1 <= hs0; vs1 <= vs0; slot1 <= slot0; half1 <= card_l ? d[1] : d[0] ^ flip_l;
        // (lead1 and buf1 count only in DE) a black line; the picture from SDRAM
        lead1 <= black || (obuf && (k == 8'd192 || gl != 0)); buf1 <= obuf || ov_px || flip_l;
        if (ph) begin
            de <= de1; hs <= hs1; vs <= vs1;
            if (de1) begin
                if (lead1) rgb <= 24'h0;
                else if (buf1 && (!card_l || c[5]))         // (the marks' picture: green's low bit set where it is opaque)
                    rgb <= {c[15:11], c[15:13], c[10:5], c[10:9], c[4:0], c[4:2]};
                else
                    rgb <= {live_q[5:0], live_q[5:4], live_q[11:6], live_q[11:10], live_q[17:12], live_q[17:16]};
            end else rgb <= slot1 ? {8'd0, slot_n, 13'b0} : 24'h0;
        end
    end
endmodule
`default_nettype wire
