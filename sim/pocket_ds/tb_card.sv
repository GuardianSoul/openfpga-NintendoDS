`timescale 1ns/1ps
// nds_video against its version before the help card (old_nds_video: card_test.py renames it): random layouts, rotation,
// fill, gap and Picture in Picture with card = 0 must give the same output on every clock, the same SDRAM writes and
// reads; with card = 1 (Touch: Mark Points) the old one draws the bottom screen alone, doubled, and the new one must
// differ only where the firmware's picture (+card=HEX, from tb_walk), as large as the screen, is opaque, and write nothing.
module tb_card;
    localparam FRAMES = 40;
    reg clk = 0; always #5 clk = !clk;
    reg reset = 1, vid_t = 0;
    reg px_valid = 0, px_eng = 0, line_start = 0, swap = 0, touch = 0, pen = 0, gap = 0, pip_on = 0, fill = 0, card = 0, shown = 0;
    reg [1:0] layout_in = 0, rotation = 0, corner = 0;
    reg [2:0] cur_col = 0;
    reg [7:0] px_line = 0, px_x = 0, cur_x = 100, cur_y = 80;
    reg [17:0] px_rgb = 0;
    reg [8:0] vcount = 0;
    reg [31:0] mem [0:65535];              // BUF_W's two buffers
    wire [1:0] w_req, r_req, de, hs, vs;
    wire [23:0] w_addr [0:1], r_addr [0:1], rgb [0:1];
    wire [31:0] w_data [0:1];
    wire [15:0] under [0:1];
    reg [1:0] w_ack = 0, r_ack = 0, r_rv = 0;
    reg [31:0] r_data [0:1];
    old_nds_video old (.clk, .reset, .vid_t, .layout_in, .rotation, .gap, .dbl_in(pip_on || card), .pip(card ? 3'd0 : pip_on && shown ? 3'd1 + corner : 3'd0),
        .fill, .touch, .pen, .cur_x, .cur_y, .cur_col, .marker(1'b0), .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .line_start, .vcount, .swap, .frame_pulse(),
        .w_req(w_req[0]), .w_addr(w_addr[0]), .w_data(w_data[0]), .w_ack(w_ack[0]), .w_hot(), .r_req(r_req[0]), .r_addr(r_addr[0]), .r_ack(r_ack[0]),
        .r_rvalid(r_rv[0]), .r_rdata(r_data[0]), .underruns(under[0]), .layout(), .rgb(rgb[0]), .de(de[0]), .hs(hs[0]), .vs(vs[0]));
    nds_video dut (.clk, .reset, .vid_t, .layout_in, .rotation, .gap, .dbl_in(pip_on || card), .pip(card ? {shown, 2'b00} : pip_on ? {shown, corner} : 3'd0), .card,
        .fill, .touch, .pen, .cur_x, .cur_y, .cur_col, .px_valid, .px_eng, .px_line, .px_x, .px_rgb, .line_start, .vcount, .swap, .frame_pulse(),
        .w_req(w_req[1]), .w_addr(w_addr[1]), .w_data(w_data[1]), .w_ack(w_ack[1]), .w_hot(), .r_req(r_req[1]), .r_addr(r_addr[1]), .r_ack(r_ack[1]),
        .r_rvalid(r_rv[1]), .r_rdata(r_data[1]), .underruns(under[1]), .layout(), .rgb(rgb[1]), .de(de[1]), .hs(hs[1]), .vs(vs[1]));
    integer cyc = 0, hc = 0, vc = 262, errs = 0, frames = 0, strips = 0, cards = 0, i, ox = 0, oy = -2, f;
    integer left [0:1];
    reg [23:0] ra [0:1];
    reg card_o = 0, shown_o = 0, card_g = 0, shown_g = 0, deq = 0;
    string file, out;
    reg [15:0] c;
    reg [23:0] want;
    initial begin
        left[0] = 0; left[1] = 0;
        for (i = 0; i < 65536; i++) mem[i] = $urandom;
        if (!$value$plusargs("card=%s", file)) $fatal(1, "+card= missing");
        f = $value$plusargs("ppm=%s", out) ? $fopen(out, "w") : 0;
        if (f != 0) $fwrite(f, "P3\n512 384\n255\n");
    end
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
                    $display("%s: frames %0d, with the card %0d, its pixels %0d, errors %0d, late lines %0d", errs == 0 && strips > 30000 && under[1] == 0 ? "CARD PASS" : "CARD FAIL", frames, cards, strips, errs, under[1]);
                    if (f != 0) $fclose(f);
                    $finish;
                end
                card <= frames >= FRAMES - 12; shown <= frames >= FRAMES - 10 || $urandom % 4 != 0 && frames < FRAMES - 12; corner <= $urandom;
                pip_on <= $urandom; layout_in <= frames >= FRAMES - 12 ? 2'd2 : $urandom % 3; rotation <= frames >= FRAMES - 12 || $urandom % 2 == 0 ? 2'd0 : $urandom % 3;
                fill <= frames < FRAMES - 12 && $urandom % 4 == 0; gap <= $urandom; touch <= 1; pen <= $urandom; cur_col <= frames % 6; cur_x <= $urandom; cur_y <= $urandom % 192;
            end
            if (vc == 1 && frames == FRAMES - 11) $readmemh(file, mem);      // (the writer is off: the firmware draws now)
            if (vc == 1) begin card_g = card; shown_g = shown; end
            if (vc == 2) begin card_o = card_g; shown_o = shown_g; end
            line_start <= 1; vcount <= vc;
        end
        if (vc < 192 && hc >= 3000 && hc < 4024) begin       // both engines' pixels
            px_valid <= !hc[0]; px_eng <= hc[1]; px_line <= vc; px_x <= (hc - 3000) >> 2; px_rgb <= card ? {3'd4, 3'(vc >> 4), 12'(hc >> 5)} : $urandom;
        end
        for (i = 0; i < 2; i++) begin
            w_ack[i] <= w_req[i] && !w_ack[i]; r_ack[i] <= r_req[i] && !r_ack[i] && left[i] == 0; r_rv[i] <= 0;
            if (w_req[i] && !w_ack[i] && i == 1) mem[w_addr[1][15:0]] <= w_data[1];
            if (r_req[i] && !r_ack[i] && left[i] == 0) begin ra[i] = r_addr[i]; left[i] = 4; end
            else if (left[i] != 0) begin r_rv[i] <= 1; r_data[i] <= mem[ra[i][15:0]]; ra[i] = ra[i] + 1; left[i] = left[i] - 1; end
        end
        if (!reset && frames > 1 && errs < 20) begin
            if (card_g && vc > 4 && w_req[1]) begin $display("ERROR a write while the card shows"); errs++; end
            if (!card_g && (w_req[0] != w_req[1] || (w_req[0] && {w_addr[0], w_data[0]} != {w_addr[1], w_data[1]}))) begin $display("ERROR the writer, frame %0d line %0d", frames, vc); errs++; end
            if (!card_o && vc != 2 && (r_req[0] != r_req[1] || (r_req[0] && r_addr[0] != r_addr[1]))) begin $display("ERROR the reader, frame %0d line %0d", frames, vc); errs++; end
            if ({de[0], hs[0], vs[0]} != {de[1], hs[1], vs[1]}) begin $display("ERROR the timing, frame %0d line %0d", frames, vc); errs++; end
        end
        // the output picture: one pixel per change of vid_t (the outputs hold it for four clocks)
        if (vs[0]) oy = -2;
        if (cyc[1:0] == 2'd1) begin
            deq <= de[0]; ox = de[0] ? (deq ? ox + 1 : 0) : 0;
            if (de[0] && !deq) oy = oy + 1;
            if (!reset && frames > 1 && errs < 20) begin
                want = rgb[0];
                if (card_o && shown_o && de[0] && oy >= 0 && oy < 384 && ox < 512) begin
                    c = 16'(mem[oy / 2 * 128 + ox / 4] >> (ox / 2 % 2 * 16));
                    if (c[5]) begin want = {c[15:11], c[15:13], c[10:5], c[10:9], c[4:0], c[4:2]}; strips++; end
                end
                if (rgb[1] != want) begin $display("ERROR the picture, frame %0d x %0d y %0d: %h, expected %h (card %0d)", frames, ox, oy, rgb[1], want, card_o); errs++; end
            end
            if (f != 0 && frames == FRAMES - 4 && vc > 2 && de[1] && oy >= 0 && oy < 384) $fwrite(f, "%0d %0d %0d\n", rgb[1][23:16], rgb[1][15:8], rgb[1][7:0]);
        end
        if (vc == 0 && hc == 0 && card_o) cards++;
    end
endmodule
