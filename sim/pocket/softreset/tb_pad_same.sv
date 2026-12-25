// psx_pocket_pad against REF (pad_same.sh), both on ticks: random presses of every key (START seldom; SELECT holds around the
// brush, tap and hold windows, combo keys, the D-pad) must give the same buttons and combos on every clock.
`timescale 1ns/1ps
module tb_pad_same;
    logic clk = 0; always #5 clk = !clk;
    logic reset_n = 0; logic [15:0] keys = 0; logic [5:0] div = 0; logic [5:0] en = 6'h3F;
    wire tick = &div; always @(posedge clk) div <= div + 1'b1;
    wire [15:0] b_n, b_r; wire [5:0] c_n, c_r;
    psx_pocket_pad u_new (.clk1x(clk), .reset_n, .apf_keys(keys), .tick, .combo_enable(en), .dpad_combo_enable(1'b0),
        .buttons(b_n), .combos(c_n), .dpad_combos(), .docked());
    psx_pocket_pad_ref u_ref (.clk1x(clk), .reset_n, .apf_keys(keys), .tick, .combo_enable(en), .dpad_combo_enable(1'b0),
        .buttons(b_r), .combos(c_r), .dpad_combos(), .docked());
    longint clks = 0, bad = 0, sel_out = 0, combos_n = 0;
    int unsigned rs = 32'd777;
    function automatic int rnd(int m); rs = rs * 32'd1664525 + 32'd1013904223; return (rs >> 8) % m; endfunction
    always @(negedge clk) if (reset_n) begin
        if (rnd(40) == 0) keys[14] <= !keys[14];                    // SELECT
        if (rnd(25) == 0) keys[13:4] <= keys[13:4] ^ 10'(1 << rnd(10));
        if (rnd(400) == 0) keys[15] <= !keys[15];
        if (rnd(30) == 0) keys[3:0] <= 4'(rnd(16));
        if (rnd(200000) == 0) en <= 6'(rnd(64));
    end
    always @(negedge clk) if (reset_n) begin
        clks++; if (b_n[14]) sel_out++; if (c_n != 0) combos_n++;
        if (b_n !== b_r || c_n !== c_r) begin bad++; if (bad <= 5) $display("clk %0d: buttons %h/%h combos %h/%h keys %h", clks, b_n, b_r, c_n, c_r, keys); end
    end
    initial begin
        repeat (4) @(negedge clk); reset_n = 1;
        wait (clks == 4000000);
        $display("%s: %0d clocks, %0d differing; SELECT to the game %0d, combos %0d", bad == 0 && sel_out > 0 && combos_n > 0 ? "SAME" : "DIFFER", clks, bad, sel_out, combos_n);
        $finish;
    end
endmodule
