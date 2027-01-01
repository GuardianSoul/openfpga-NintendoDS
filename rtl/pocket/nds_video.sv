// SPDX-License-Identifier: MIT
// DS screens to the APF scaler for the DS core (docs/phase2-integration.md,
// "Video"), on clk_sys (67.03 MHz). Phase 1's nds_screens with the test
// pattern replaced by the 2D engine's pixel stream.
//
// The 2D engine draws line n of both engines from the HBlank of DS line n,
// for up to one DS line (rtl/ds/nds_disp.sv), so line n is complete by the
// HBlank of line n+1. Every layout's frame starts at DS line 2 with VS, an
// HS four pixel clocks later and one black lead line (meant for a line the
// APF scaler drops, which it does not: NOLEAD); the live screen's line m goes out during DS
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
// VID2X (docs/results/stacked-layout): clk_vid = clk_sys / 2 (33.5 MHz). Every layout above keeps its pixel clock of four
// clk_sys: its outputs change once every four clocks, on the clk_sys edge midway between two clk_vid edges (ph), and the
// clk_vid edge between those (ph2 without ph) takes the same pixel with APF video_skip set, HS and VS low; the scaler gets
// the same pixels, lines and slot words. Only S21's short lines use every clk_vid edge (fast: 512 pixels in 1,024 clocks).
// S21, Core Setting "Screen Mode" Focused Screen (big21: [1] from SELECT + R, Large Bottom, else Large Top), stacked and unrotated only: one 512 x 576
//   picture in scaler slot 3, the large screen pixel-doubled (512 x 384, live, as Picture in Picture's) and the other at
//   256 x 192, centered, from SDRAM as the stacked bottom screen. Large Top: VS and the lead line as one fast short line at
//   DS line 2's start, as Large Bottom's, and no HS in that line's second half (one HS per DE line); the live top screen, then from DS line 195 the
//   bottom screen's 192 lines and the pad, short lines of 1,400 clocks as stacked (700 clk_vid: HS, 7, 512 DE, the slot
//   word), ending in DS line 258; Large Bottom's are 1,544 clocks (772 clk_vid);
//   Large Bottom: the order of the DS's screens kept, so the frame starts at DS line 195 (pad, VS and the lead line, the top
//   screen's 192 lines from SDRAM) and the bottom screen goes out live from DS line 3: the small screen is the DS frame before
//   the large one's (as Picture in Picture's small screen).
// FF, Fast Forward (nds_ff, docs/results/fast-forward-20261227): line_start and vcount are the output's raster, which goes on at its
//   pace while the DS's lines pass faster. While it runs (ff_g) every layout shows both screens from SDRAM: a drawn frame's are written
//   into the buffer fpar names, the top screen's lines at the buffer's first half, the bottom's at the second (as STK_FLIP's, but both
//   through the stage, half a screen's), and shown from buffer rpar once the frame is finished: the live screen's lines through the
//   ring too, a line ahead, as flip's but the right way up. The first frame (ff_first) is still shown live while it is written.
//   Picture in Picture's small screen is hidden meanwhile (core_top_ds): the ring has one screen's lines.
// STK_FLIP: stacked rotated right is the rotated-left slot 2 with the picture turned over here (frees slot 3): both screens
//   to SDRAM (two frame buffers, fpar), the frame from the previous DS frame's: bottom screen lines 191..0 at the live
//   screen's pace, then the top screen's 191..0 as the short lines, pixels right to left.
// NOLEAD: the lead line without DE, HS or slot word, so the picture's first row is the first DE line. The Pocket shows the first DE line
//   after VS (a 256 x 192 screenshot of 2026-12-16: row 0 black, the DS's row 0 in row 1), so with the lead line every layout stood a
//   row low and lost its last one; openfpga-PlayStation found the same (LEAD_LINE 2: no first line is lost once VS and HS are apart). Every picture is then an even number
//   of lines (192, 384, 474, 576, 460), so dpar keeps the pad line back too. VS stays where it is, and the single layouts' HS (one a
//   line, all frame long, 4 pixel clocks after VS); the others keep one HS a DE line: none on the lead and the pad line.
// ROOM (docs/results/room-blocks-20261231): the same outputs on the same clocks from less logic. The stage takes and gives single pixels, as the live
//   RAM does for STK_FLIP's top screen: one hold register for both, and none in front of the stage.
`default_nettype none
module nds_video #(parameter [23:0] BUF_W = 24'h38_0000, parameter bit VID2X = 0, parameter bit S21 = 0, parameter bit STK_FLIP = 0, parameter bit FF = 0, parameter bit NOLEAD = 0, parameter bit ROOM = 0,
    // X230 (Fill Screen with 230 real lines, docs/results/fill-230-20261231): on Picture in Picture's canvas with the large screen in the middle (mid:
    // with the small screen in any of its places too, docs/results/fill-stretch-20261231), the 19
    // lines above and below it show the live screen's px_line 237 to 255 and 192 to 210, if the screen's engine sent them; else they stay black, and
    // while the screens change places (3D on both screens in turn), when each has such lines only in every second picture
    parameter bit X230 = 0,
    // LQ (nds_disp LQ): lines come in their order, but not each in its own line's time: each brings the screens' bit it was drawn with (px_swap), and none is
    // to start while two are still to be copied to SDRAM (px_full: the stage has no third half)
    parameter bit LQ = 0) (
    input wire clk, reset,
    input wire vid_t,                       // toggles on every clk_vid edge (the output phase)
    input wire [1:0] layout_in,
    input wire [1:0] rotation,              // Core Setting "Screen Mode" Rotate CW/CCW: 0 off, 1 left, 2 right (scaler slots 2/3
                                            // stacked, 4/5 one screen: package.py's rotated video.json modes)
    input wire gap,                         // Core Setting "Screen Mode" Show Screen Gap: stacked and unrotated only (slot 7)
    input wire dbl_in,                      // Picture in Picture, its small screen hidden or not, or setup runs: the 512 x 460 canvas,
                                            // slot 5 (hidden too, the maintainer 2026-12-22: another slot made the Pocket's scaler flicker)
    input wire pip,                         // Picture in Picture's small screen shows (one screen, unrotated, Fill off)
    input wire [2:0] pos,                   // nds_controls pip_pos, its place, clockwise: 0 bottom right, 1 bottom, 2 bottom
                                            // left, 3 left, 4 top left, 5 top, 6 top right, 7 right (hidden: 3, the large screen centered)
    input wire mid,                         // X230: Fill Screen's 230 lines: the large screen in the middle of the canvas whatever pos is
    input wire [1:0] alpha,                 // its transparency in quarters: 0 none, 1 25%, 2 50%, 3 75%
    input wire card,                        // Touch: Mark Points runs (layout_in 2, dbl_in, pos 3, no pip of its own): pip shows the
                                            // marks instead, the 256 x 192 picture the firmware draws at BUF_W (sw/scpu/cache.c
                                            // mark_step), over the whole screen and as large, clear where green's low bit is 0
    input wire [1:0] big21,                 // S21: [0] the 2:1 layout (stacked, unrotated), [1] the bottom screen large
    input wire fill,                        // Core Setting "Aspect Ratio": Fill Screen, single-screen layouts only
                                            // (slot 6, 10:9); stacked and rotated layouts keep their slots
    input wire touch, pen,
    input wire mic,                         // a button blows into the microphone: the cursor is a red microphone (2026-12-28)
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
    input wire px_swap,                     // LQ: the one of px_line
    output wire px_full,
    output wire frame_pulse,                // one clock at DS line 0
    // FF: nds_ff's on, first, store, flip, fresh
    input wire ff_on, ff_first, ff_store, ff_flip, ff_fresh,
    output wire ff_take,                    // a fresh frame is shown from here on
    input  wire [7:0] ff_spd,               // the speed for the mark, in tenths (BCD)
    output wire ff_vbusy,                   // a line is still on its way to SDRAM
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
    output reg de = 0, hs = 0, vs = 0,
    output reg skip = 0                     // VID2X: APF video_skip, the clk_vid edge that repeats a pixel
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
    // one screen, unrotated, Fill off: each pixel and line twice (dbl), two output lines per DS line (halves of 2,130 clocks).
    // Picture in Picture (the maintainer 2026-12-21): a 512 x 460 canvas (cv, the Pocket's 10:9), the large screen's 512 x 384 at the
    // end away from the small one (76 black lines beside that; small one left or right: 38 above and 38 below), always in DS
    // lines 3-194, so the canvas starts (VS and the lead line) in DS line 2, 246 or 227 and ends before 233, 214 or 195. The
    // other screen, written to SDRAM as the stacked bottom screen is but into two frame buffers (fpar), covers 256 x 192 of
    // it: at the bottom from the buffer being written (its rows go out 38 DS lines and more after they are written: the
    // large screen's own frame), else from the finished one (no tearing)
    reg dbl_g = 0, dbl_l = 0, fpar = 0, fpar_l = 0;
    // What a canvas shows is taken once, as the one before it ends (or the canvas layout starts): the small screen or not,
    // its place and transparency, the marks. So nothing changes inside a canvas, and hiding or showing never leaves one out.
    // The small screen is written in every frame of the canvas layout, hidden too, so the finished buffer is never an old
    // one; but not with the marks, which are in it (wr_g). After those a place that starts before DS line 0 shows it one
    // canvas later
    reg pip_l = 0, wr_g = 0;                // the small screen (or the marks) shows; this frame's small screen is written
    reg cv_g = 0, cv_l = 0, act = 0;        // the canvas; a canvas is going out (its lead line was): it ends as it started
    reg [1:0] alpha_l = 0;
    reg [2:0] pos_l = 0;
    reg mid_l = 0;
    wire p_mid = pos_l[1:0] == 2'd3, p_top = pos_l[2] && !p_mid;
    wire cmid = p_mid || (X230 && mid_l);   // the canvas has the large screen in the middle: it goes out from DS line 246 to 214
    // the DS line before the small screen's first (the marks': the large screen's), whose second half fetches its row 0
    wire [8:0] ov0 = !cv_g || card_l ? 9'd2 : p_mid ? 9'd50 : p_top ? (cmid ? 9'd246 : 9'd227) : cmid ? 9'd117 : 9'd136;
    wire ov_init = line_start && vcount == ov0;
    reg card_l = 0;
    // one screen rotated right (the maintainer 2026-12-14, option 1): the rotated-left slot 4 with the picture turned over here, from the
    // previous frame in SDRAM (one frame later than live): lines bottom up, pixels right to left; frees slot 5 for PiP
    reg flip_g = 0, flip_l = 0;
    reg s21_g = 0, s21_l = 0, s21b_g = 0, s21b_l = 0;   // S21: the 2:1 layout; the bottom screen large
    reg sflip_g = 0, sflip_l = 0;                       // STK_FLIP: stacked, turned over (rotation right)
    // FF: ff_g, this frame's screens go to the buffers; ffd_g, the live screen is shown from there too (ffd_l from line 2 on); ffq_g, the
    // frame before's went there; rpar, the buffer shown, and ff_r, the reader has it: both change where no line of the picture before
    // is still to come: line 2 (the gap's short lines run into line 1), Large Bottom's buffer at line 194, where its first line is fetched
    reg ff_g = 0, ffd_g = 0, ffd_l = 0, ffq_g = 0, ff_r = 0, rpar = 0;
    assign ff_take = FF && line_start && vcount == (S21 && s21b_g ? 9'd194 : 9'd2);
    reg swap_r = 0; always @(posedge clk) swap_r <= swap;      // (one clock later: powcnt1[15] -> the line buffers' data was #4596's worst path)
    always @(posedge clk) begin
        if (line_start) dl <= vcount;
        if (t_last || (line_start && !obuf)) begin t <= 0; h <= !line_start && !obuf; end
        else if (t != 13'h1FFF) t <= t + 1'b1;
        if (line_start && vcount == 0) begin
            gen_layout <= layout_in; top_a <= swap_r; gap_g <= gap && layout_in == 0 && rotation == 0;
            dbl_g <= dbl_in && layout_in != 0 && rotation == 0 && !fill; cv_g <= dbl_in && layout_in != 0 && rotation == 0 && !fill;
            flip_g <= layout_in != 0 && rotation == 2'd2;
            wr_g <= dbl_in && layout_in != 0 && rotation == 0 && !fill && !card_l && !(FF && ff_on);
            if (S21) begin
                s21_g <= big21[0] && layout_in == 0 && rotation == 0; s21b_g <= big21[0] && big21[1] && layout_in == 0 && rotation == 0;
                if (big21[0] && layout_in == 0 && rotation == 0) dbl_g <= 1'b1;        // the large screen's lines doubled
            end
            if (STK_FLIP) sflip_g <= layout_in == 0 && rotation == 2'd2;
            if (FF) begin ff_g <= ff_on; ffd_g <= ff_on && !ff_first; ffq_g <= ff_g; end
        end
        if (ff_take && ff_fresh) rpar <= fpar;
        if (FF && line_start && vcount == 2) begin
            ff_r <= ff_g;
            // the first frame is read while it is written (the short lines follow its lines); turned over, the one before it is shown
            if (ff_first) rpar <= fpar ^ (rotation == 2'd2);
        end
        if (line_start && vcount == 0 && !(FF && ff_on && !ff_first) || (FF && ff_flip)) fpar <= !fpar;
        if (line_start && vcount == 2) begin layout <= gen_layout; gap_l <= gap_g; dbl_l <= dbl_g; cv_l <= cv_g; flip_l <= flip_g;
            s21_l <= S21 && s21_g; s21b_l <= S21 && s21b_g; sflip_l <= STK_FLIP && sflip_g; ffd_l <= FF && ffd_g; end
        // (the buffer read is !fpar_l: the finished frame's; the small screen at the bottom the one being written, at the top,
        // where it starts before DS line 0, that same one)
        if (ov_init) fpar_l <= fpar ^ (cv_g && !card_l && !p_mid);
        if (cv_take) begin
            pos_l <= pos; mid_l <= X230 && mid; alpha_l <= alpha; card_l <= cv_g && card;
            pip_l <= cv_g && pip && (card || wr_g || !(pos[2] || pos[1:0] == 2'd3));    // (the bottom places show the frame to come)
        end
        if (reset) begin t <= 0; h <= 0; dl <= 0; end
    end
    // (S21: Large Bottom's short lines 1,544 clocks, to fill DS lines 195 to 2; Large Top's 1,400, as stacked: its pad line
    // then ends in DS line 258, not 208 clocks before VS (1,544: the first line flickered on the Pocket, NDSPlay060))
    wire t_last = obuf ? t == (S21 && s21b_l ? 13'd1543 : gap_l ? 13'd1051 : 13'd1399) : dbl_l && !h && t == 13'd2129;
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
    // (X230: the 19 lines below, 192 to 210, go where line 191 went, whatever a game does to POWCNT1 in the vertical blank)
    wire new_px_line = px_line != sw_line && !(X230 && px_line[7:5] == 3'b110);
`ifdef NDS_SWAP_LINE0_MUT
    wire top_l = top_a;                     // (mutation: the frame's bit, latched at line 0, as before)
`else
    // Each consumer already gates its write with px_valid.
    wire top_l = LQ ? px_swap : new_px_line ? swap_r : sw_held;
`endif
    always @(posedge clk) if (px_valid && new_px_line) begin sw_line <= px_line; sw_held <= swap_r; end
    wire bot_px = px_eng == top_l;
    wire big_b = S21 && s21b_g;                              // S21 Large Bottom: the bottom screen live, the top one to SDRAM
    wire live_eng = gen_layout == 2'd2 || big_b ? top_l : !top_l;     // the engine the live screen shows
    wire x_px = X230 && px_line[7:6] == 2'd3;                 // an extra line's pixel: not for SDRAM
    wire wsel = x_px ? 1'b0 : FF && ff_g ? ff_store : gen_layout == 0 ? (STK_FLIP && sflip_g) || (bot_px ^ big_b) : flip_g ? px_eng == live_eng : wr_g && px_eng != live_eng;   // the screen written to SDRAM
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
    wire crs_core = (ay0 && ax5) || (ax0 && ay5);           // the white cross
    wire crs_area = ((ay1 && ax6) || (ax1 && ay6)) && !(ax0 && ay0);     // the cross and its outline, not the centre
    // the microphone, in the same 13 x 13 pixels: per row its white and white + outline, bit n the columns n off the middle
    function automatic [13:0] mic_r(input [3:0] y);
        case (y)
            4'd0: mic_r = {7'b0000000, 7'b0000111};
            4'd1: mic_r = {7'b0000011, 7'b0000111};
            4'd2: mic_r = {7'b0000011, 7'b0000111};
            4'd3: mic_r = {7'b0000011, 7'b0011111};
            4'd4: mic_r = {7'b0001011, 7'b0011111};
            4'd5: mic_r = {7'b0001011, 7'b0011111};
            4'd6: mic_r = {7'b0001011, 7'b0011111};
            4'd7: mic_r = {7'b0001000, 7'b0011111};
            4'd8: mic_r = {7'b0000111, 7'b0011111};
            4'd9: mic_r = {7'b0000001, 7'b0001111};
            4'd10: mic_r = {7'b0000001, 7'b0001111};
            4'd11: mic_r = {7'b0000111, 7'b0001111};
            4'd12: mic_r = {7'b0000000, 7'b0001111};
            default: mic_r = 14'd0;
        endcase
    endfunction
    wire [2:0] mic_n = dx[3:0] >= 4'd6 ? 3'(dx[3:0] - 4'd6) : 3'(4'd6 - dx[3:0]);
    wire [13:0] mic_w = mic_r(dy[3:0]);
    wire mic_core = mic_w[4'd7 + mic_n], mic_area = ax6 && ay6 && mic_w[{1'b0, mic_n}];
    wire cur_core = mic ? mic_core : crs_core, cur_area = mic ? mic_area : crs_area;
    // CURSOR_END
    wire cursor = touch && bot_px && cur_area;
    // px_rgb is {B, G, R}, 6 bits each
    wire [17:0] cur_c = mic || cur_col == 3'd2 ? 18'h0003F : cur_col == 3'd1 ? 18'h3FFC0 : cur_col == 3'd3 ? 18'h00FFF :
                        cur_col == 3'd4 ? 18'h3F400 : cur_col == 3'd5 ? 18'h00FC0 : 18'h3FFFF;
    // Fast Forward's mark: the speed reached ("1.4x", 3 x 5 dots of 2 x 2 pixels, white on black) in the corner of the top
    // screen, or of the bottom one where that is the only one shown. Here it follows every layout; the game's own picture
    // (its captures, a save state) never has it
    wire mk = FF && ff_on && bot_px == (gen_layout == 2'd2) && px_line[7:4] == 4'd0 && px_x[7:5] == 3'd0;
    wire [3:0] mk_c = px_x[4] ? (px_x[3] ? 4'd11 : ff_spd[3:0]) : px_x[3] ? 4'd10 : ff_spd[7:4];
    function automatic [2:0] mk_f(input [6:0] a);  // a character's row (1 the top one), the left dot first; codes 12-15 never come
        casez (a)
            {4'd0, 3'd1}: mk_f = 3'b111; {4'd0, 3'd2}: mk_f = 3'b101; {4'd0, 3'd3}: mk_f = 3'b101; {4'd0, 3'd4}: mk_f = 3'b101; {4'd0, 3'd5}: mk_f = 3'b111;
            {4'd1, 3'd1}: mk_f = 3'b010; {4'd1, 3'd2}: mk_f = 3'b110; {4'd1, 3'd3}: mk_f = 3'b010; {4'd1, 3'd4}: mk_f = 3'b010; {4'd1, 3'd5}: mk_f = 3'b111;
            {4'd2, 3'd1}: mk_f = 3'b111; {4'd2, 3'd2}: mk_f = 3'b001; {4'd2, 3'd3}: mk_f = 3'b111; {4'd2, 3'd4}: mk_f = 3'b100; {4'd2, 3'd5}: mk_f = 3'b111;
            {4'd3, 3'd1}: mk_f = 3'b111; {4'd3, 3'd2}: mk_f = 3'b001; {4'd3, 3'd3}: mk_f = 3'b111; {4'd3, 3'd4}: mk_f = 3'b001; {4'd3, 3'd5}: mk_f = 3'b111;
            {4'd4, 3'd1}: mk_f = 3'b101; {4'd4, 3'd2}: mk_f = 3'b101; {4'd4, 3'd3}: mk_f = 3'b111; {4'd4, 3'd4}: mk_f = 3'b001; {4'd4, 3'd5}: mk_f = 3'b001;
            {4'd5, 3'd1}: mk_f = 3'b111; {4'd5, 3'd2}: mk_f = 3'b100; {4'd5, 3'd3}: mk_f = 3'b111; {4'd5, 3'd4}: mk_f = 3'b001; {4'd5, 3'd5}: mk_f = 3'b111;
            {4'd6, 3'd1}: mk_f = 3'b111; {4'd6, 3'd2}: mk_f = 3'b100; {4'd6, 3'd3}: mk_f = 3'b111; {4'd6, 3'd4}: mk_f = 3'b101; {4'd6, 3'd5}: mk_f = 3'b111;
            {4'd7, 3'd1}: mk_f = 3'b111; {4'd7, 3'd2}: mk_f = 3'b001; {4'd7, 3'd3}: mk_f = 3'b001; {4'd7, 3'd4}: mk_f = 3'b001; {4'd7, 3'd5}: mk_f = 3'b001;
            {4'd8, 3'd1}: mk_f = 3'b111; {4'd8, 3'd2}: mk_f = 3'b101; {4'd8, 3'd3}: mk_f = 3'b111; {4'd8, 3'd4}: mk_f = 3'b101; {4'd8, 3'd5}: mk_f = 3'b111;
            {4'd9, 3'd1}: mk_f = 3'b111; {4'd9, 3'd2}: mk_f = 3'b101; {4'd9, 3'd3}: mk_f = 3'b111; {4'd9, 3'd4}: mk_f = 3'b001; {4'd9, 3'd5}: mk_f = 3'b111;
            {4'd10, 3'd1}: mk_f = 3'b000; {4'd10, 3'd2}: mk_f = 3'b000; {4'd10, 3'd3}: mk_f = 3'b000; {4'd10, 3'd4}: mk_f = 3'b000; {4'd10, 3'd5}: mk_f = 3'b010;
            {4'd11, 3'd1}: mk_f = 3'b000; {4'd11, 3'd2}: mk_f = 3'b101; {4'd11, 3'd3}: mk_f = 3'b010; {4'd11, 3'd4}: mk_f = 3'b101; {4'd11, 3'd5}: mk_f = 3'b000;
            7'b11?????: mk_f = 'x;
            default: mk_f = 3'd0;
        endcase
    endfunction
    wire [2:0] mk_r = mk_f({mk_c, px_line[3:1]});
    wire mk_on = px_x[2:1] == 2'd1 ? mk_r[2] : px_x[2:1] == 2'd2 ? mk_r[1] : px_x[2:1] == 2'd3 && mk_r[0];
    wire [17:0] pix = mk ? {18{mk_on}} : cursor ? ((cur_core ^ pen) ? cur_c : 18'h00000) : px_rgb;     // the colour / black

    // live screen: four lines
    reg [17:0] live [0:1023];
    always @(posedge clk) if (px_valid && px_eng == live_eng) live[{px_line[1:0], px_x}] <= pix;
    reg [17:0] live_q = 0;
    wire dl_up = X230 && (dl[8] || dl[7:5] == 3'd7);         // the canvas's lines before DS line 0
    wire x_ln;                                               // this output line shows an extra line that came
    generate if (X230) begin : g_x230
        reg [3:0] ok = 0;                                    // its slot of the live buffer has one
        reg [2:0] sw_n = 0;                                  // pictures since the screens changed places
        reg sw_o = 0;
        always @(posedge clk) begin
            if (line_start) ok[vcount[1:0] + {1'b0, vcount[8] || vcount[7:4] == 4'hF}] <= 1'b0;       // (DS line n's line is n, or n - 263 from 244 on: n + 1)
            if (px_valid && x_px && px_eng == live_eng && px_x == 8'hFF) ok[px_line[1:0]] <= sw_n == 0 && !(px_line[5] && (LQ ? px_swap : swap_r) != sw_o);      // (the lines above, 237 to 255: not after a swap either)
            if (frame_pulse) begin sw_o <= swap_r; sw_n <= swap_r != sw_o ? 3'd7 : sw_n - 3'(sw_n != 0); end
        end
        wire [1:0] xm = dl[1:0] + (dl_up ? 2'd2 : 2'd1);     // m, below
        reg xl = 0; always @(posedge clk) xl <= ok[xm];      // (a line's constant: registered, it stands before the blend's sum)
        assign x_ln = xl;
    end else begin assign x_ln = 1'b0; end endgenerate

    // ---------------- stacked: bottom screen to SDRAM ----------------
    // two-line stage of RGB565 pairs; a line is written once its x = 255 is in
    // (STK_FLIP: the bottom screen's lines; the top screen's are copied from the live RAM, which takes them as in the
    // stacked layout, four lines deep, and shows nothing in that mode: the frame comes from SDRAM. No second stage block)
    reg [31:0] stage [0:255];
    reg [15:0] even_pix = 0;
    wire [15:0] p565 = {pix[5:1], pix[11:6], pix[17:13]};
    reg [7:0] w_line = 0, w_next = 0;
    reg w_scr = 0, w_nscr = 0;              // STK_FLIP: the line being copied / waiting is the bottom screen's
    wire px_scr = ((STK_FLIP && sflip_g) || (FF && ff_g)) && bot_px;
    wire ff_w = FF && ff_g;                 // (FF: the stage's halves are the screens, whose lines come in turn, not two lines of one)
    reg [6:0] wi = 0;
    reg w_busy = 0, w_pend = 0, w_rd = 0;
    assign ff_vbusy = FF && (w_busy || w_pend);
    assign px_full = LQ && w_pend;
    reg [31:0] stage_q = 0;
    // STK_FLIP, the top screen's line: the live RAM read twice a word (the even pixel in the w_rd clock, then the odd
    // one, held while the request waits); w_hold keeps the even one
    wire w_live = STK_FLIP && sflip_g && !w_scr && !ff_w;
    reg [15:0] w_hold = 0;
    reg w_rd_d = 0;
    // a request's address and data are its counters' and the stage RAM's output, held until it's taken
    // (the buffer's base has no bits below the line: no adders)
    assign w_addr = {BUF_W[23:17], BUF_W[16] ^ w_scr, BUF_W[15] ^ ((wr_g || flip_g || (STK_FLIP && sflip_g) || ff_w) && fpar), w_line, wi};
    wire [15:0] live565 = {live_q[5:1], live_q[11:6], live_q[17:13]};
    reg [15:0] stage_p [0:511];             // ROOM: the two lines pixel by pixel (stage and stage_q are then not used)
    reg [15:0] stage_pq = 0;
    wire [15:0] w_pix = w_live ? live565 : stage_pq;
    assign w_data = ROOM ? {w_pix, w_hold} : w_live ? {live565, w_hold} : stage_q;
    generate if (ROOM) begin : g_room
        always @(posedge clk) begin
            if (px_valid && wsel && !(STK_FLIP && sflip_g && !px_scr && !ff_w)) stage_p[{ff_w ? px_scr : px_line[0], px_x}] <= p565;
            stage_pq <= stage_p[{ff_w ? w_scr : w_line[0], wi, !w_rd}];
        end
    end endgenerate
    always @(posedge clk) begin
        if (!ROOM && px_valid && wsel && !(STK_FLIP && sflip_g && !px_scr && !ff_w)) begin
            if (!px_x[0]) even_pix <= p565;
            else stage[{ff_w ? px_scr : px_line[0], px_x[7:1]}] <= {p565, even_pix};
        end
        if (!ROOM) stage_q <= stage[{ff_w ? w_scr : w_line[0], wi}];
        w_rd_d <= w_rd;
        if (w_rd_d) w_hold <= ROOM ? w_pix : live565;
    end
    always @(posedge clk) begin
        if (w_ack) w_req <= 0;
        if (reset) begin w_busy <= 0; w_pend <= 0; w_req <= 0; end
        else begin
            if ((gen_layout == 0 || wr_g || flip_g || ff_w) && px_valid && wsel && px_x == 8'd255) begin
                if (w_busy) begin w_pend <= 1; w_next <= px_line; w_nscr <= px_scr; end
                else begin w_busy <= 1; w_line <= px_line; w_scr <= px_scr; wi <= 0; w_rd <= 1; end
            end
            if (w_busy) begin
                if (w_rd) w_rd <= 0;                        // stage_q follows {w_line, wi}
                else if (!w_req) begin
                    w_req <= 1;
                end else if (w_ack) begin
                    if (wi == 7'd127) begin
                        if (w_pend) begin w_pend <= 0; w_line <= w_next; w_scr <= (STK_FLIP || FF) && w_nscr; wi <= 0; w_rd <= 1; end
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
        // (STK_FLIP: the other screen's same line waiting is the normal pair, not behind)
        else if ((w_pend && !(((STK_FLIP && sflip_g) || ff_w) && w_next == w_line)) || (px_valid && wsel && px_line != w_line)) w_hot <= 1'b1;

    // ---------------- stacked: bottom screen from SDRAM ----------------
    reg [31:0] ring [0:255];
    reg [7:0] f_line = 0, ready_line = 8'hFF;
    reg [4:0] fq = 0;
    reg [1:0] fw = 0;
    reg fetching = 0;
    reg [7:0] k = 0;
    reg [6:0] gl = 0;                       // gap lines left before the bottom screen's
    wire buf_start = obuf && t_first;
    reg r_scr = 0;                          // STK_FLIP: the fetch is the bottom screen's (the first half after the turn)
    // (core_top_ds has no fast forward with the marks' picture)
    assign r_addr = {BUF_W[23:17], BUF_W[16] ^ r_scr, BUF_W[15] ^ (ff_r ? rpar : ((pip_l && !card_l) || flip_l || (STK_FLIP && sflip_l)) && !fpar_l), f_line, fq, 2'b00};
    // the doubled layout's half lines and Picture in Picture rows (cur: this half line's output line, 511 in DS line
    // 2's second half; q: the next one, whose overlay line is fetched now)
    // (counters, not subtractions: orow is the overlay row this half line shows, frow the next; they step as a half line ends)
    // (10 bits: a frame's 526 half lines never bring a row back. Where a canvas ends the count is past the small screen's
    // rows for the next place too, and the marks show only some frames after their canvas came: no reset there)
    reg [9:0] orow = 0, frow = 0;
    always @(posedge clk)
        // the first half of the DS line before the overlay's has the row before the first in frow, -1
        // (orow too: a picture cut short there, Picture in Picture to the marks, would count its line as late)
        if (ov_init) begin orow <= 10'h3FF; frow <= 10'h3FF; end
        else if (line_start || (t_last && !obuf)) begin orow <= frow; frow <= frow + 1'b1; end
    wire [9:0] oy = orow, qy = frow;
    // the marks (card) cover the doubled screen: 384 rows, each of the picture's lines twice, fetched before its first
    wire oy_in = !oy[9] && (card_l ? oy[8:7] != 2'b11 : !oy[8] && oy[7:6] != 2'b11);
    wire qy_in = !qy[9] && (card_l ? qy[8:7] != 2'b11 && !qy[0] : !qy[8] && qy[7:6] != 2'b11);
    wire live_line = dl >= 3 && dl <= 194;                   // the live screen's lines, the output's picture lines but for the canvas
    wire lead_line = dl == (!cv_l || !(cmid || p_top) ? 9'd2 : cmid ? 9'd246 : 9'd227) && !(S21 && s21b_l);     // (S21 Large Bottom: the lead line is k FF, in the short lines)
    wire pad_line = layout != 0 && dl == (!cv_l || p_top && !cmid ? 9'd195 : cmid ? 9'd214 : 9'd233);   // single layouts; stacked pads with k == 192
    // the next canvas's settings are taken: in the second half of the pad line, or as the canvas layout starts (or ends)
    wire cv_take = (line_start && vcount == 2 && !(cv_l && cv_g)) || (cv_l && !act && pad_line && h);
    reg dpar = 0, pad_q = 0;                                 // (the output's, below)
    wire pad_s = NOLEAD && t_first ? dpar : pad_q;           // (from the line's first clock on: its HS can be taken there)
    // the canvas's lines: from its lead line's VS to its pad line. A canvas that started before DS line 0 stops there when
    // the layout changes away, at an even number of lines (EVEN_LINES, below)
`ifdef NDS_VIDEO_CUT_MUT
    wire pic_line = cv_l ? act && !lead_line && !pad_line : live_line;      // (mutant: it runs into the next layout)
`else
    wire pic_line = cv_l ? act && !lead_line && !pad_line && (cv_g || pad_s) : live_line;
`endif
    wire pip_vis = pip_l && pic_line;
    wire pip_fetch = pip_l && t_first && qy_in;

    // a line's fetch starts: flipped, as DS line v starts (output line v - 2, shown in DS line v + 1, is source line 193 - v);
    // Picture in Picture, the next half line's row; stacked, line 0 before the bottom half starts, then line k + 1 while
    // line k shows
    // STK_FLIP: the bottom screen's lines 191..0 as the single screen's flip, then (DS line 194, the short lines) the top
    // screen's 191..0
    wire fl_any = flip_l || (STK_FLIP && sflip_l);
    // FF: the live screen's half of the picture comes from SDRAM, upright (ff_u: fetched now; ff_ul: in the line going out)
    wire ff_u = FF && ffd_g && !fl_any && (!obuf || vcount == 9'd2), ff_ul = FF && ffd_l && !fl_any && !obuf;
    wire l_bot = gen_layout == 2'd2 || (S21 && s21b_g) || (STK_FLIP && sflip_l);      // that screen is the bottom one
    // (Large Bottom's last short line goes out while line 2 fetches the live screen's first)
    wire f_1st = (!obuf || (FF && vcount == 9'd2)) && vcount != 9'd194;
    wire f_go = ((fl_any || ff_u) && line_start && vcount >= 9'd2 && vcount <= 9'd193) || pip_fetch ||
                (layout == 0 && line_start && vcount == 9'd194) || (buf_start && gl == 0 && k < 8'd191);
    // (one adder: STK_FLIP's live half as the flip, ~v + 194; its DS line 194 fetch, line 191, ~194 + 130; then f_line - 1)
    wire fa = flip_l || (STK_FLIP && sflip_l && !obuf);
    // (FF: line v - 2, and line 0 in DS line 194)
    wire [7:0] f_next = (fa ? ~vcount[7:0] : ff_u ? vcount[7:0] : f_line) + (STK_FLIP && sflip_l && !obuf && vcount == 9'd194 ? 8'd130 : fa ? 8'd194 :
                        ff_u ? (vcount == 9'd194 ? 8'd62 : 8'd254) :
                        STK_FLIP && sflip_l ? 8'hFF : 8'd1);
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
        else if (f_go) begin f_line <= f_next; fq <= 0; fw <= 0; fetching <= 1; r_req <= 1; if (STK_FLIP || FF) r_scr <= FF && flip_l ? ffq_g && l_bot : FF && (vcount == 9'd2 ? ff_g : ff_r) ? f_1st == l_bot : STK_FLIP && sflip_l && f_1st; end
        // (the stacked and the Picture in Picture fetches ask for lines 0..191 in turn: before the first, -1)
        if (ov_init && !flip_g && !(STK_FLIP && sflip_g) && !(FF && ffd_g)) f_line <= 8'hFF;
        // (S21 Large Bottom: k FE and FF are the pad and the lead line; STK_FLIP: the short lines show line 191 - k)
        if (buf_start && gl == 0 && k != 8'd192 && !(S21 && k[7:1] == 7'h7F) &&
            (fetching || ready_line != (STK_FLIP && sflip_l ? ~k + 8'd192 : k))) underruns <= underruns + 1'b1;
        if (pip_vis && t_first && oy_in && (fetching || ready_line != (card_l ? oy[8:1] : oy[7:0]))) underruns <= underruns + 1'b1;
    end
    always @(posedge clk) begin
        if (reset) begin obuf <= 0; k <= 0; end
        else if (layout == 0 && line_start && vcount == 9'd195) begin obuf <= 1; k <= S21 && s21b_l ? 8'hFE : 8'd0; gl <= gap_l ? 7'd90 : 7'd0; end
        else if (obuf && t_last) begin
            if (gl != 0) gl <= gl - 1'b1;                                  // a gap line
            else if (k == (S21 && s21b_l ? 8'd191 : 8'd192)) obuf <= 0; else k <= k + 1'b1;     // 192: the pad line (Large Bottom: FE)
        end
    end

    // ---------------- output (one pixel per four clocks) ----------------
    reg vt_s = 0, vt_d = 0;
    always @(posedge clk) begin vt_s <= vid_t; vt_d <= vt_s; end
    // (VID2X: vid_t toggles every two clocks; ph2 updates the outputs on the clk_sys edge between two clk_vid edges, ph
    // on every other of those)
    wire ph2 = VID2X && vt_s == vt_d;
    wire ph = VID2X ? ph2 && vt_s : vt_s != vt_d;   // the clock after the one that saw a clk_vid edge
    // S21's short lines: a pixel every two clocks; Large Top's lead line too (DS line 2's first half), as Large Bottom's
    // (k FF), and its second half without HS: the frame starts as Large Bottom's and has one HS per DE line (NDSPlay060b:
    // 579 HS for 578 DE lines, VS and the lead slow, and the first line still flickered on the Pocket)
    wire lt_lead = S21 && s21_l && !s21b_l && dl == 2;
    wire fast = VID2X && S21 && s21_l && (obuf || (lt_lead && !h));
    wire [1:0] m = dl[1:0] + (dl_up ? 2'd2 : 2'd1);          // the picture line dl - 3's low bits
    // d, the output pixel: one subtraction, from t's pixel clocks, for every kind of line. Wide enough that its top bits
    // are the DE window, so no compares: 256 pixels from clock 400 of a DS line, 240 of a short one (16 with the gap), and
    // doubled 512 from clock 32 of a half line
    wire [10:0] pc = fast ? t[11:1] : t[12:2];       // the pixel clock in the line
    wire [10:0] d = pc - (dbl_l ? 11'd8 : !obuf ? 11'd100 : gap_l ? 11'd4 : 11'd60);
`ifdef NDS_VIDEO_WIN_MUT
    wire win = dbl_l ? !d[9] : d[9:8] == 2'd0;          // (mutant: one window bit dropped)
`else
    wire win = dbl_l ? d[10:9] == 2'd0 : d[10:8] == 3'd0;  // (d[10]: Large Top's fast lead half line runs to pixel clock 1,064)
`endif
    // VS on DS line 2, its HS four pixels later (APF: HS at least 3 clocks
    // after VS; on the same clock openfpga-PlayStation saw a stray row above the
    // picture), then one black lead DE line, unless NOLEAD (#65 and #72/#87 had
    // a coloured row at the top; HS was moved and the lead line added at once,
    // so the lead line was taken for the cure; the odd line count came after)
    wire vs_k = S21 && obuf && k == 8'hFF;
    wire black = ((lead_line && !NOLEAD) || pad_line) && !h;         // (doubled: their first halves)
    // Every VS-to-VS interval has an even number of DE lines, layout switches included (openfpga-PlayStation EVEN_LINES: after an
    // odd one the scaler leaves part of a top row unwritten until another odd one; Focused Screen's SELECT + L/R switches
    // gave 963 lines, or 193 and 1, so Large Top's first line flickered after some switches, NDSPlay060b). dpar: the DE
    // lines since VS, odd, counted at the outputs as the scaler counts them; a pad line goes out only when they are odd
    // (pad_q, taken at its start). A steady frame's count before its pad is always odd, so its pad always goes out
    wire pad_now = (obuf && (k == 8'd192 || (S21 && k == 8'hFE))) || (pad_line && !h);
`ifdef NDS_VIDEO_PAD_MUT
    wire show = obuf || pic_line || black;             // (mutant: every pad line out)
`else
    wire show = (obuf || pic_line || black) && !(pad_now && !pad_s) && !(NOLEAD && vs_k);   // this line has DE, and the slot word after it
`endif
    always @(posedge clk) if (t_first) pad_q <= dpar;
    // the lead line's VS waits for a run of short lines to end (Large Bottom's run reaches DS line 2: a switch from it put
    // the next layout's VS inside its last line, and another at that line's end)
    wire ld = lead_line && !h && !obuf;
    wire de0 = show && win;
    // (NOLEAD: one HS per DE line, but in the layouts of one screen, 263 for 192. Picture in Picture's canvas had 526 to 564 for its
    // 460: on a Pocket the right half of its first row could stay red, seen on dark screens (0.6.0, up to 620 for 462; found and
    // fixed by ollisulopuisto, openfpga-NintendoDS pull request 26)
    wire hs0 = pc == (ld || vs_k ? 11'd4 : 11'd0) && (NOLEAD ? show || (layout != 0 && !cv_l) :
                                                      obuf || layout != 0 || live_line || (lead_line && !(lt_lead && h)));
    wire vs0 = (ld || vs_k) && pc == 0;
    wire slot0 = show && d[7:0] == 0 && d[10:8] == (dbl_l ? 3'd2 : 3'd1);
    // a Picture in Picture pixel (or the marks'): columns 0-255, 256-511 or, in the middle, 128-383
    wire p_cen = pos_l[1:0] == 2'd1, p_right = pos_l[1:0] == 2'd0 ? !pos_l[2] : pos_l[2];
    wire ov_px = pip_vis && oy_in && (card_l || (p_cen ? d[8] ^ d[7] : d[8] == p_right));
    always @(posedge clk)
        if (reset || !cv_l || pad_line) act <= 1'b0;
        else if (vs0) act <= 1'b1;
    reg [31:0] ring_q = 0;
    reg de1 = 0, hs1 = 0, vs1 = 0, slot1 = 0, buf1 = 0, half1 = 0, lead1 = 0, fast1 = 0;
    // the scaler slot word's slot: stacked 0, one screen 1; rotated (2026-10-28: all layouts) stacked
    wire one = layout != 0;
    // 2 (left) and 3 (right), one screen 4 (left) and 5 (right); Fill Screen, one screen unrotated: 6 (the maintainer,
    // 2026-11-14: two stacked screens can't fill the Pocket, so stacked stays Original)
    // (STK_FLIP: stacked rotated right in slot 2, turned over here; S21: the 2:1 picture in slot 3)
    wire [2:0] slot_n = rotation == 2'd1 ? (one ? 3'd4 : 3'd2) : rotation == 2'd2 ? (one ? 3'd4 : STK_FLIP ? 3'd2 : 3'd3) :
                        fill && one ? 3'd6 : gap_l && !one ? 3'd7 : S21 && s21_l && !one ? 3'd3 : dbl_l && one ? 3'd5 : {2'b00, one};
    wire [15:0] c = half1 ? ring_q[31:16] : ring_q[15:0];
    // the pixel: the SDRAM picture's s (op: opaque), the live screen's l (black in the canvas's other lines) or, Picture in
    // Picture's small screen with transparency, both by quarters: (2 a + b + c) / 4, each of the three s or l
    wire op = buf1 && (!card_l || c[5]);    // (the marks' picture: green's low bit set where it is opaque)
    wire [1:0] al = cv_l && !card_l && !(FF && ffd_l) ? alpha_l : 2'd0;
    wire [17:0] s = {c[4:0], c[4], c[10:5], c[15:11], c[15]};                    // {B, G, R}, 6 bits each
    wire [17:0] l = cv_l && !live_line && !x_ln ? 18'd0 : live_q;
    wire [17:0] xa = op && al != 2'd3 ? s : l, xb = op && al != 2'd2 ? s : l, xc = op && al == 2'd0 ? s : l;
    wire [7:0] mr = {1'b0, xa[5:0], 1'b0} + {2'b0, xb[5:0]} + {2'b0, xc[5:0]};
    wire [7:0] mg = {1'b0, xa[11:6], 1'b0} + {2'b0, xb[11:6]} + {2'b0, xc[11:6]};
    wire [7:0] mb = {1'b0, xa[17:12], 1'b0} + {2'b0, xb[17:12]} + {2'b0, xc[17:12]};
    always @(posedge clk) begin
        // (S21's short lines: the small screen at pixels 128..383; STK_FLIP's: line 191 - k, right to left)
        ring_q <= ring[STK_FLIP && sflip_l && obuf ? {!k[0], ~d[7:1]} : fl_any ? {!m[0], ~d[7:1]} : ff_ul ? {m[0], dbl_l ? d[8:2] : d[7:1]} :
                       {card_l ? oy[1] : dbl_l && !(S21 && obuf) ? oy[0] : k[0], card_l ? d[8:2] : (S21 && obuf && s21_l) || (pip_l && p_cen) ? {~d[7], d[6:1]} : d[7:1]}];
        live_q <= live[w_live ? {w_line[1:0], wi, !w_rd} : {m, dbl_l ? d[8:1] : d[7:0]}];   // (STK_FLIP: shows nothing)
        de1 <= de0; hs1 <= hs0; vs1 <= vs0; slot1 <= slot0; half1 <= card_l || (ff_ul && dbl_l) ? d[1] : d[0] ^ fl_any; fast1 <= fast;
        // (lead1 and buf1 count only in DE) a black line; the picture from SDRAM (S21: the pad, the lead line k FF, and
        // the short lines' sides)
        lead1 <= black || (obuf && (k == 8'd192 || gl != 0)) || (S21 && obuf && (k[7:1] == 7'h7F || (s21_l && d[8] == d[7])));
        buf1 <= obuf || ov_px || fl_any || (ff_ul && live_line);
        if (VID2X && ph2 && !ph && !fast1) begin hs <= 1'b0; vs <= 1'b0; skip <= 1'b1; end    // the repeated pixel
        if (ph || (fast1 && ph2)) begin
            de <= de1; hs <= hs1; vs <= vs1; if (VID2X) skip <= 1'b0;
            if (vs1) dpar <= 1'b0; else if (de1 && !de) dpar <= !dpar;
            if (de1) begin
                if (lead1) rgb <= 24'h0;
                else rgb <= {mr[7:2], op ? mr[6:5] : mr[7:6], mg[7:2], mg[7:6], mb[7:2], op ? mb[6:5] : mb[7:6]};
            end else rgb <= slot1 ? {8'd0, slot_n, 13'b0} : 24'h0;
        end
    end
endmodule
`default_nettype wire
