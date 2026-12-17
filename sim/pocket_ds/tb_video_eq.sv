`timescale 1ns/1ps
// nds_video against an earlier version of itself (old_nds_video: video_eq.py renames it), the same inputs and the same memory
// answers for both: every output must be equal on every clock (an address or data only with its request). Two frames with each
// random choice of layout, rotation, fill, gap, Picture in Picture and card, as core_top_ds drives them; some frames have a
// memory so slow that lines come late. In DS line 2 the reader's address may differ: the one fetch there that nothing shows.
module tb_video_eq;
    parameter FRAMES = 160;
    reg clk = 0; always #5 clk = !clk;
    reg reset = 1, vid_t = 0;
    reg px_valid = 0, px_eng = 0, line_start = 0, swap = 0, touch = 0, pen = 0, gap = 0, pip_on = 0, fill = 0, card = 0;
    reg [1:0] layout_in = 0, rotation = 0;
    reg [2:0] cur_col = 0, pip = 0;
    reg [7:0] px_line = 0, px_x = 0, cur_x = 100, cur_y = 80;
    reg [17:0] px_rgb = 0;
    reg [8:0] vcount = 0;
    reg w_ack = 0, r_ack = 0, r_rvalid = 0;
    reg [31:0] r_rdata = 0, mem [0:65535];
    wire [1:0] fp, w_req, w_hot, r_req, de, hs, vs;
    wire [23:0] w_addr [0:1], r_addr [0:1], rgb [0:1];
    wire [31:0] w_data [0:1];
    wire [15:0] under [0:1];
    wire [1:0] lay [0:1];
`define PORTS(i) (.clk, .reset, .vid_t, .layout_in, .rotation, .gap, .dbl_in(card || (pip_on && pip[2])), .pip, .card, .fill, .touch, .pen, .cur_x, .cur_y, \
        .cur_col, .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .line_start, .vcount, .swap, .frame_pulse(fp[i]), .w_req(w_req[i]), .w_addr(w_addr[i]), \
        .w_data(w_data[i]), .w_ack, .w_hot(w_hot[i]), .r_req(r_req[i]), .r_addr(r_addr[i]), .r_ack, .r_rvalid, .r_rdata, .underruns(under[i]), \
        .layout(lay[i]), .rgb(rgb[i]), .de(de[i]), .hs(hs[i]), .vs(vs[i]))
    old_nds_video old `PORTS(0);
    nds_video dut `PORTS(1);
    integer cyc = 0, hc = 0, vc = 262, errs = 0, frames = 0, left = 0, wait_r = 0, wait_w = 0, slow = 0, des = 0, mode, i;
    integer seen [0:11];
    reg [23:0] ra;
    initial begin for (i = 0; i < 65536; i++) mem[i] = $urandom; for (i = 0; i < 12; i++) seen[i] = 0; end
    task bad(input string what); if (errs < 12) $display("ERROR %s: frame %0d line %0d clock %0d (layout %0d rotation %0d pip %b card %0d)", what, frames, vc, hc, layout_in, rotation, pip, card); errs++; endtask
    always @(posedge clk) begin
        cyc <= cyc + 1; vid_t <= cyc[2];
        if (cyc == 20) reset <= 0;
        line_start <= 0; px_valid <= 0;
        hc = hc == 4259 ? 0 : hc + 1;
        if (hc == 0) begin
            vc = vc == 262 ? 0 : vc + 1;
            if (vc == 0) begin
                frames++;
                if (frames == FRAMES) begin
                    $write("%s: %0d frames, %0d clocks of picture, %0d differences, %0d late lines; frames a mode:", errs == 0 && under[0] != 0 ? "VIDEO PASS" : "VIDEO FAIL", frames, des, errs, under[0]);
                    for (i = 0; i < 12; i++) $write(" %0d", seen[i]);
                    $display(""); $finish;
                end
            end
            // the settings change between frames, at any line before the frame's first
            if (vc == 230 && frames % 2 == 1) begin
                mode = (frames / 2) < 11 ? frames / 2 : $urandom % 11;     // (11, Mark Points: card_test.py)
                card <= mode == 11; pip_on <= mode >= 7 && mode <= 10; gap <= mode == 1;
                layout_in <= mode <= 2 ? 2'd0 : mode == 11 ? 2'd2 : 2'd1 + 2'($urandom % 2);
                rotation <= mode == 2 ? 2'd1 + 2'($urandom % 2) : mode == 5 ? 2'd1 : mode == 6 ? 2'd2 : 2'd0;
                fill <= mode == 4;
                pip <= mode == 11 ? {1'($urandom % 4 != 0), {2{1'($urandom)}}} : mode >= 7 && mode <= 10 ? {1'($urandom % 8 != 0), 2'(mode - 7)} : 3'd0;
            end
            if (vc == 231) begin touch <= $urandom % 4 != 0; pen <= $urandom; cur_col <= $urandom % 6; cur_x <= frames % 3 == 0 ? ($urandom % 12) - 6 : $urandom; cur_y <= frames % 5 == 0 ? $urandom % 7 : $urandom % 192; slow <= frames % 7 == 6; end
            if (vc == 250) seen[mode]++;
            if ($urandom % 64 == 0) swap <= !swap;
            line_start <= 1; vcount <= vc;
        end
        if (vc < 192 && hc >= 3000 && hc < 4024) begin       // both engines' pixels
            px_valid <= !hc[0]; px_eng <= hc[1]; px_line <= vc; px_x <= (hc - 3000) >> 2; px_rgb <= $urandom;
        end
        w_ack <= 0; r_ack <= 0; r_rvalid <= 0;
        if (w_req[0] && !w_ack) begin if (wait_w == 0) begin w_ack <= 1; mem[w_addr[0][15:0]] <= w_data[0]; wait_w = $urandom % 8 == 0 ? $urandom % 60 : $urandom % 10; end else wait_w = wait_w - 1; end
        if (left != 0) begin if ($urandom % 4 != 0) begin r_rvalid <= 1; r_rdata <= mem[ra[15:0]]; ra = ra + 1; left = left - 1; end end
        else if (r_req[0] && !r_ack) begin if (wait_r == 0) begin r_ack <= 1; ra = r_addr[0]; left = 4; wait_r = slow ? $urandom % 90 : $urandom % 20; end else wait_r = wait_r - 1; end
        if (!reset && frames > 0) begin
            if (fp[0] != fp[1] || lay[0] != lay[1]) bad("the frame or the layout");
            if (w_req[0] != w_req[1] || w_hot[0] != w_hot[1] || (w_req[0] && {w_addr[0], w_data[0]} != {w_addr[1], w_data[1]})) bad("the writer");
            if (r_req[0] != r_req[1] || (r_req[0] && vc != 2 && r_addr[0] != r_addr[1])) bad("the reader");
            if (under[0] != under[1]) bad("the late lines");
            if ({de[0], hs[0], vs[0]} != {de[1], hs[1], vs[1]}) bad("the timing");
            if (rgb[0] != rgb[1]) bad("the picture");
            if (de[0]) des++;
        end
    end
endmodule
