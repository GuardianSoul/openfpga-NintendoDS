`timescale 1ns/1ps
// The cursor in nds_video (sim/pocket_ds/cursor_test.py): every pixel of the bottom screen with the cursor at the corners, the edges and
// at random places, the cross and Blow's microphone, against the bitmaps the test writes (cur_ref.svh: core_ref, area_ref [y][x])
module tb_cursor;
    reg clk = 0; always #5 clk = !clk;
    reg reset = 1, touch = 1, mic = 0, pen = 0, px_eng = 0, swap = 0; reg [2:0] col = 0; reg [7:0] cx = 0, cy = 0, x = 0, y = 0; reg [17:0] rgb = 18'h12345;
    nds_video #(.VID2X(1), .S21(1), .STK_FLIP(1), .FF(1)) dut (.clk, .reset, .vid_t(1'b0), .layout_in(2'd0), .rotation(2'd0), .gap(1'b0), .dbl_in(1'b0), .pip(1'b0), .pos(3'd0), .alpha(2'd0),
        .card(1'b0), .fill(1'b0), .big21(2'd0), .touch, .mic, .pen, .cur_x(cx), .cur_y(cy), .cur_col(col), .px_valid(1'b1), .px_eng, .px_line(y), .px_x(x), .px_rgb(rgb), .line_start(1'b0),
        .vcount(9'd0), .swap, .w_ack(1'b0), .r_ack(1'b0), .r_rvalid(1'b0), .r_rdata(32'd0), .ff_on(1'b0), .ff_first(1'b0), .ff_store(1'b0), .ff_flip(1'b0), .ff_fresh(1'b0));
`include "cur_ref.svh"
    integer bad = 0, n = 0, k, i, j, dx, dy, on = 0; reg [17:0] want, c; reg in, bot;
    initial begin
        repeat (8) @(posedge clk); reset = 0; repeat (4) @(posedge clk);
        for (k = 0; k < 60; k++) begin
            case (k / 2) 0: {cx, cy} = 16'h0000; 1: {cx, cy} = {8'd255, 8'd191}; 2: {cx, cy} = {8'd3, 8'd188}; 3: {cx, cy} = {8'd252, 8'd2}; 4: {cx, cy} = {8'd128, 8'd96}; default: {cx, cy} = {8'($urandom), 8'($urandom % 192)}; endcase
            mic = k & 1; pen = k / 2 % 3 == 2; touch = k / 2 != 9; col = k / 2 % 6; rgb = $urandom; px_eng = k / 2 % 7 != 6; swap = 1;
            repeat (4) @(posedge clk);
            for (j = 0; j < 192; j++) for (i = 0; i < 256; i++) begin
                x = i; y = j; #1; bot = dut.bot_px;       // (whose pixel it is: tb_video_eq's)
                dx = i - cx + 6; dy = j - cy + 6; in = dx >= 0 && dx < 13 && dy >= 0 && dy < 13;
                c = mic ? 18'h0003F : col == 1 ? 18'h3FFC0 : col == 2 ? 18'h0003F : col == 3 ? 18'h00FFF : col == 4 ? 18'h3F400 : col == 5 ? 18'h00FC0 : 18'h3FFFF;
                want = in && touch && bot && area_ref[mic][dy][dx] ? (core_ref[mic][dy][dx] ^ pen ? c : 18'd0) : rgb;
                n++; if (want !== rgb) on++;
                if (dut.pix !== want) begin bad++; if (bad < 5) $display("ERROR mic %b cursor %0d %0d pixel %0d %0d: %h, want %h", mic, cx, cy, i, j, dut.pix, want); end
            end
        end
        $display("%s: %0d pixels, %0d of them the cursor's, %0d wrong", bad == 0 && on > 3000 ? "CURSOR PASS" : "CURSOR FAIL", n, on, bad); $finish;
    end
endmodule
