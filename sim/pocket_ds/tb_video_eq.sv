`timescale 1ns/1ps
// nds_video against an earlier version of itself (old_nds_video: video_eq.py renames it), the same inputs and the same memory
// answers for both: every output must be equal on every clock (an address or data only with its request). Two frames with each
// random choice of layout, rotation, fill, gap, Picture in Picture and card, as core_top_ds drives them; some frames have a
// memory so slow that lines come late. In DS line 2 the reader's address may differ: the one fetch there that nothing shows.
// The new side's VID2X, S21 and STK_FLIP (docs/results/stacked-layout) with Screen Mode's 2:1 options off: S21 and STK_FLIP
// must change nothing but stacked rotated right (STK_FLIP: those frames are left out, sim/pocket_ds/tb_video_layout.sv
// checks them); VID2X gets vid_t twice as fast and must give the same pixels at the same clocks, HS and VS only on the
// clk_vid edge the old side takes, the edge between with skip set.
// SAME = 1: the old side is a version with the same parameters (VID2X, S21, STK_FLIP), and every mode is compared exactly,
// stacked rotated right and the 2:1 layouts (big21) included.
// VEQ_ROOM (video_room.py; with SAME): the old side is a version with every parameter of the card, both have NOLEAD and FF, the new one ROOM;
// FFON: Fast Forward runs in some of the frames (its settings at random); Mark Points and the microphone too.
module tb_video_eq;
    parameter FRAMES = 160;
    parameter bit VID2X = 0, S21 = 0, STK_FLIP = 0, SAME = 0;
    // NOPIP: Picture in Picture and the marks never on (its canvas, 2026-12-21: tb_pip.sv), every other mode against a REF
    // from before it; the new side's place and transparency random
    parameter bit NOPIP = 0;
    parameter bit NOLT = 0;
    parameter bit NOLB = 0;                 // (SAME: big21 always 00, Focused Screen built in but never chosen: every other mode and
                                            // every switch between them exact against a REF whose 2:1 switches differ)                 // (SAME: no Large Top, big21 01 as Large Bottom: a REF whose Large Top differs)
    reg vid_t2 = 0;
    wire skip, skip0, old_ph;
    reg [1:0] big21 = 0;
    reg old_upd = 0;
    integer skips = 0;
    reg clk = 0; always #5 clk = !clk;
    reg reset = 1, vid_t = 0;
    reg px_valid = 0, px_eng = 0, line_start = 0, swap = 0, touch = 0, pen = 0, gap = 0, pip_on = 0, fill = 0, card = 0;
    reg [1:0] layout_in = 0, rotation = 0;
    reg [2:0] cur_col = 0, pip = 0;
    reg [7:0] px_line = 0, px_x = 0, cur_x = 100, cur_y = 80;
    reg [17:0] px_rgb = 0;
    reg [8:0] vcount = 0;
    reg w_ack = 0, r_ack = 0, r_rvalid = 0;
    reg [31:0] r_rdata = 0, mem [0:131071];
    wire [1:0] fp, w_req, w_hot, r_req, de, hs, vs;
    wire [23:0] w_addr [0:1], r_addr [0:1], rgb [0:1];
    wire [31:0] w_data [0:1];
    wire [15:0] under [0:1];
    wire [1:0] lay [0:1];
`ifdef VEQ_SWQ                              // (a REF without the swap bit's own register: its bit a clock later)
    reg swap_o = 0; always @(posedge clk) swap_o <= swap;
`else
    wire swap_o = swap;
`endif
`define PORTS(i) (.clk, .reset, .vid_t, .layout_in, .rotation, .gap, .dbl_in(card || (pip_on && pip[2])), .pip, .card, .fill, .touch, .pen, .cur_x, .cur_y, \
        .cur_col, .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .line_start, .vcount, .swap, .frame_pulse(fp[i]), .w_req(w_req[i]), .w_addr(w_addr[i]), \
        .w_data(w_data[i]), .w_ack, .w_hot(w_hot[i]), .r_req(r_req[i]), .r_addr(r_addr[i]), .r_ack, .r_rvalid, .r_rdata, .underruns(under[i]), \
        .layout(lay[i]), .rgb(rgb[i]), .de(de[i]), .hs(hs[i]), .vs(vs[i]))
`ifdef VEQ_SAME                             // (video_eq.py -GSAME=1: Verilator checks the pins of an unused generate branch too)
        old_nds_video #(.VID2X(VID2X), .S21(S21), .STK_FLIP(STK_FLIP)
`ifdef VEQ_ROOM
            , .FF(FF), .NOLEAD(NOLEAD)
`endif
            ) old (.clk, .reset, .vid_t(VID2X ? vid_t2 : vid_t), .layout_in,
            .rotation, .gap, .dbl_in(card || (pip_on && pip[2])), .card, .fill, .touch, .pen, .cur_x, .cur_y,
`ifdef VEQ_POS                              // (the REF has Picture in Picture's canvas: its place and transparency)
            .pip(pip[2]), .pos(3'(frames * 5)), .alpha(2'(frames)),
`else
            .pip,
`endif
            .cur_col, .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .line_start, .vcount, .swap(swap_o), .frame_pulse(fp[0]), .w_req(w_req[0]),
            .w_addr(w_addr[0]), .w_data(w_data[0]), .w_ack, .w_hot(w_hot[0]), .r_req(r_req[0]), .r_addr(r_addr[0]), .r_ack, .r_rvalid,
            .r_rdata, .underruns(under[0]), .layout(lay[0]), .rgb(rgb[0]), .de(de[0]), .hs(hs[0]), .vs(vs[0]), .big21, .skip(skip0)
`ifdef VEQ_ROOM
            , .mic(mic), .ff_on(f_on), .ff_first(f_first), .ff_store(f_store), .ff_flip(f_flip), .ff_fresh(f_fresh), .ff_spd(f_spd), .ff_take(f_take[0]), .ff_vbusy(f_busy[0])
`endif
            );
        assign old_ph = old.ph;
`else
        old_nds_video old `PORTS(0);
        assign skip0 = 1'b0;
        assign old_ph = old.ph;
`endif
`define PORTSN (.clk, .reset, .vid_t(VID2X ? vid_t2 : vid_t), .layout_in, .rotation, .gap, .dbl_in(card || (pip_on && pip[2])), .pip(pip[2]), .pos(3'(frames * 5)), .alpha(2'(frames)), .card, .fill, .touch, .mic(mic), .pen, .cur_x, .cur_y, \
        .cur_col, .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .line_start, .vcount, .swap, .frame_pulse(fp[1]), .w_req(w_req[1]), .w_addr(w_addr[1]), \
        .w_data(w_data[1]), .w_ack, .w_hot(w_hot[1]), .r_req(r_req[1]), .r_addr(r_addr[1]), .r_ack, .r_rvalid, .r_rdata, .underruns(under[1]), \
        .layout(lay[1]), .rgb(rgb[1]), .de(de[1]), .hs(hs[1]), .vs(vs[1]), .big21, .skip(skip), \
        .ff_on(f_on), .ff_first(f_first), .ff_store(f_store | ffr[3]), .ff_flip(f_flip), .ff_fresh(f_fresh), .ff_spd(f_spd), .ff_take(f_take[1]), .ff_vbusy(f_busy[1]))
    // (FF: Fast Forward built in, and off; ff_store at random, which must change nothing)
    parameter bit FF = 0;
    parameter bit NOLEAD = 0, FFON = 0;
    parameter int ROOM = 0;
    reg mic = 0, f_on = 0, f_first = 0, f_store = 0, f_flip = 0, f_fresh = 0;
    reg [7:0] f_spd = 8'h10;
    wire [1:0] f_take, f_busy;
`ifdef VEQ_ROOM
    wire [3:0] ffr = 4'd0;
    nds_video #(.VID2X(VID2X), .S21(S21), .STK_FLIP(STK_FLIP), .FF(FF), .NOLEAD(NOLEAD), .ROOM(ROOM != 0)) dut `PORTSN;
    // (as nds_ff's: new at line 215, a finished frame waits until it is taken)
    reg f_next;
    always @(posedge clk) begin
        f_flip <= 1'b0;
        if (f_take[0]) f_fresh <= 1'b0;
        if (FFON && line_start && vcount == 9'd215) begin
            f_next = $urandom % 4 != 0;
            f_on <= f_next; f_first <= f_next && !f_on; f_store <= f_next && (!f_on || $urandom % 3 != 0);
            f_flip <= f_next && f_on && $urandom % 2 == 0;
            f_fresh <= f_next && (f_fresh || (f_on && f_store));
            f_spd <= {4'($urandom % 10), 4'($urandom % 10)};
        end
        if (line_start && vcount == 9'd231) mic <= $urandom % 4 == 0;
        if (!reset && frames > 0 && (f_take[0] != f_take[1] || f_busy[0] != f_busy[1])) bad("Fast Forward's answers");
    end
`else
    reg [3:0] ffr = 0; always @(posedge clk) ffr <= FF ? 4'($urandom) & 4'b1000 : 4'd0;
    nds_video #(.VID2X(VID2X), .S21(S21), .STK_FLIP(STK_FLIP), .FF(FF)) dut `PORTSN;
`endif
`ifdef VEQ_ROOM
    // which pairs of values the blend has shown, by transparency and color: red and blue 32 x 64 (the picture's five bits, the live screen's six),
    // green 64 x 64. Taken on the old side where a pixel of the small screen leaves
    bit [3:0] cv_r [0:2047], cv_g [0:4095], cv_b [0:2047];
    integer cv_n [0:3][0:2], cv_t;
    initial for (int a = 0; a < 4; a++) for (int c = 0; c < 3; c++) cv_n[a][c] = 0;
    always @(posedge clk)
        if (!reset && (old.ph || (old.fast1 && old.ph2)) && old.de1 && !old.lead1 && old.op && old.pip_l && !old.card_l) begin
            cv_t = old.al;
            if (!cv_r[{old.s[5:1], old.l[5:0]}][cv_t]) begin cv_r[{old.s[5:1], old.l[5:0]}][cv_t] = 1; cv_n[cv_t][0]++; end
            if (!cv_g[{old.s[11:6], old.l[11:6]}][cv_t]) begin cv_g[{old.s[11:6], old.l[11:6]}][cv_t] = 1; cv_n[cv_t][1]++; end
            if (!cv_b[{old.s[17:13], old.l[17:12]}][cv_t]) begin cv_b[{old.s[17:13], old.l[17:12]}][cv_t] = 1; cv_n[cv_t][2]++; end
        end
    final begin
        $write("blend pairs shown (of 2048 / 4096 / 2048 a transparency):");
        for (int a = 0; a < 4; a++) $write("  %0d: %0d %0d %0d", a, cv_n[a][0], cv_n[a][1], cv_n[a][2]);
        $display("");
    end
`endif
    integer cyc = 0, hc = 0, vc = 262, errs = 0, frames = 0, left = 0, wait_r = 0, wait_w = 0, slow = 0, des = 0, mode, i;
    integer seen [0:11];
    reg [23:0] ra;
    initial begin for (i = 0; i < 131072; i++) mem[i] = $urandom; for (i = 0; i < 12; i++) seen[i] = 0; end
    integer phase;                              // +phase=0..3: where the line start falls in the video clock's four clocks (on the chip: any)
    initial if (!$value$plusargs("phase=%d", phase)) phase = 0;
    task bad(input string what); if (errs < 12 || what == "the late lines" && errs < 40) $display("ERROR %s: frame %0d line %0d clock %0d (layout %0d rotation %0d pip %b card %0d)", what, frames, vc, hc, layout_in, rotation, pip, card); errs++; endtask
    always @(posedge clk) begin
        cyc <= cyc + 1; vid_t <= cyc[2];
        vid_t2 <= cyc[1:0] == 2'd3 || cyc[1:0] == 2'd0;    // (VID2X: rises one clock before vid_t changes, so ph is old's ph)
        old_upd <= old_ph;
        if (cyc == 20) reset <= 0;
        line_start <= 0; px_valid <= 0;
        hc = cyc == 0 ? phase : hc == 4259 ? 0 : hc + 1;
        if (hc == 0) begin
            vc = vc == 262 ? 0 : vc + 1;
            if (vc == 0) begin
                frames++;
                if (frames == FRAMES) begin
                    $write("%s: %0d frames, %0d clocks of picture, %0d differences, %0d late lines, %0d skip clocks; frames a mode:", errs == 0 && under[0] != 0 && (!VID2X || skips > des / 3) ? "VIDEO PASS" : "VIDEO FAIL", frames, des, errs, under[0], skips);
                    for (i = 0; i < 12; i++) $write(" %0d", seen[i]);
                    $display(""); $finish;
                end
            end
            // the settings change between frames, at any line before the frame's first
            if (vc == 230 && frames % 2 == 1) begin
                mode = (frames / 2) < (NOPIP ? 7 : 11) ? frames / 2 : $urandom % (NOPIP ? 7 : 11);     // (11, Mark Points: card_test.py)
`ifdef VEQ_ROOM
                if (frames >= 22) mode = $urandom % 12;
`endif
                card <= mode == 11; pip_on <= mode >= 7 && mode <= 10; gap <= mode == 1;
                layout_in <= mode <= 2 ? 2'd0 : mode == 11 ? 2'd2 : 2'd1 + 2'($urandom % 2);
                rotation <= mode == 2 ? (STK_FLIP && !SAME ? 2'd1 : 2'd1 + 2'($urandom % 2)) : mode == 5 ? 2'd1 : mode == 6 ? 2'd2 : 2'd0;
                fill <= mode == 4;
                big21 <= SAME && !NOLB && mode == 0 ? 2'($urandom % 4) | {NOLT, 1'b0} : 2'd0;   // (SAME: the 2:1 layouts in mode 0, stacked)
                pip <= mode == 11 ? {1'($urandom % 4 != 0), {2{1'($urandom)}}} : mode >= 7 && mode <= 10 ? {1'($urandom % 8 != 0), 2'(mode - 7)} : 3'd0;
            end
            if (vc == 231) begin touch <= $urandom % 4 != 0; pen <= $urandom; cur_col <= $urandom % 6; cur_x <= frames % 3 == 0 ? ($urandom % 12) - 6 : $urandom; cur_y <= frames % 5 == 0 ? $urandom % 7 : $urandom % 192; slow <= frames % 7 == 6; end
            if (vc == 250) seen[mode]++;
            if ($urandom % 64 == 0) swap <= !swap;
            line_start <= 1; vcount <= vc;
        end
        if (vc < 192 && hc >= 3000 && hc < 4024) begin       // both engines' pixels
            // (SAME: one engine's line, then the other's, as gpu2d draws them: STK_FLIP's earlier forms need that order)
            px_valid <= !hc[0]; px_eng <= SAME ? hc >= 3512 : hc[1]; px_line <= vc;
            px_x <= SAME ? ((hc - 3000) >> 1) & 255 : (hc - 3000) >> 2; px_rgb <= $urandom;
        end
        w_ack <= 0; r_ack <= 0; r_rvalid <= 0;
        if (w_req[0] && !w_ack) begin if (wait_w == 0) begin w_ack <= 1; mem[w_addr[0][16:0]] <= w_data[0]; wait_w = $urandom % 8 == 0 ? $urandom % 60 : $urandom % 10; end else wait_w = wait_w - 1; end
        if (left != 0) begin if ($urandom % 4 != 0) begin r_rvalid <= 1; r_rdata <= mem[ra[16:0]]; ra = ra + 1; left = left - 1; end end
        else if (r_req[0] && !r_ack) begin if (wait_r == 0) begin r_ack <= 1; ra = r_addr[0]; left = 4; wait_r = slow ? $urandom % 90 : $urandom % 20; end else wait_r = wait_r - 1; end
        if (!reset && frames > 0) begin
            if (fp[0] != fp[1] || lay[0] != lay[1]) bad("the frame or the layout");
            if (w_req[0] != w_req[1] || w_hot[0] != w_hot[1] || (w_req[0] && {w_addr[0], w_data[0]} != {w_addr[1], w_data[1]})) bad("the writer");
            if (r_req[0] != r_req[1] || (r_req[0] && vc != 2 && r_addr[0] != r_addr[1])) bad("the reader");
            if (under[0] != under[1]) bad("the late lines");
            if (SAME ? {de[0], hs[0], vs[0], skip0} != {de[1], hs[1], vs[1], skip} : de[0] != de[1] || {hs[1], vs[1]} != (skip ? 2'b00 : {hs[0], vs[0]})) bad("the timing");
            if (!SAME && (!VID2X && skip || VID2X && old_upd && skip)) bad("skip on a pixel the old side shows");
            if (skip) skips++;
            // (STK_FLIP: stacked rotated right's slot is 2, not 3; the slot word follows the Rotation input, so the lines
            // after it changes in the frame before show it)
            if (rgb[0] != rgb[1] && !(STK_FLIP && !SAME && !de[0] && rgb[0] == 24'h006000 && rgb[1] == 24'h004000 && rotation == 2'd2)) bad("the picture");
            if (de[0]) des++;
        end
    end
endmodule
