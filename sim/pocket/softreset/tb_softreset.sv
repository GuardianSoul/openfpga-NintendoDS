// The games' soft reset, L + R + START + SELECT, through nds_controls with the default settings (Screen Toggle SELECT + L/R,
// touch combos on). Every order of the four going down, and every order of them coming up: the game must see all four
// down together, and no SELECT combo may act (the layout, or PiP's corner and hidden state, stay as they were). Then the
// combos themselves: SELECT + R next layout, SELECT + L previous, SELECT + L + R back to stacked, SELECT + A touch mode.
// Screen Mode Focused Screen (focus_on): SELECT + R and SELECT + L each swap the large screen (R, R, L, L alternates),
// SELECT + L + R puts the top one large in either order; the layout doesn't move and a soft reset leaves the large
// screen; Screen Toggle Off (and a saved 2, the removed L3 option) leaves it.
`timescale 1ns/1ps
`default_nettype none
module tb_softreset;
    localparam int L = 8, R = 9, L3 = 12, SEL = 14, START = 15, A = 4;
    logic clk = 0; always #5 clk = !clk;
    logic reset = 1, frame = 0, pip_on = 0, focus_on = 0;
    logic [1:0] toggle = 0;
    wire focus_bot;
    logic [15:0] keys = 0;
    wire [15:0] ds_keys; wire [1:0] layout; wire [2:0] pip_pos, pip_alpha; wire pip_show; wire touch;
    nds_controls #(.FW(1)) u (.clk, .reset, .apf_keys(keys), .apf_type(4'd0), .apf_joy(32'd0), .frame, .combo_sel({1'b0, toggle != 0}),
        .gest(16'd0), .setup_t(1'b0), .card(), .setup(), .cur_col(), .dpad(2'd0), .rotation(2'd0),
        .layout_set(2'd0), .set_new(1'b0), .pip_on, .focus_on, .focus_bot, .pip_pos, .pip_alpha, .pip_show, .layout, .touch, .cursor(), .pen(),
        .cur_x(), .cur_y(), .pen_x(), .pen_y(), .ds_keys, .pen_take(1'b0), .io_we1(1'b0), .io_take(1'b0), .io_sel(1'b0),
        .io_wd(32'd0), .io_pend(), .io_r0(), .io_pen());
    // a DS frame every 64 clocks (the pad's timers count frames)
    int div = 0; always @(posedge clk) begin div <= div + 1; frame <= div % 64 == 63; end
    int fails = 0, cases = 0;
    logic all4 = 0;
    always @(posedge clk) if (ds_keys[L] && ds_keys[R] && ds_keys[START] && ds_keys[SEL]) all4 <= 1;
    task automatic wait_c(int n); repeat (n) @(negedge clk); endtask
    task automatic press(int k);   keys[k] = 1; wait_c(20); endtask
    task automatic release_(int k); keys[k] = 0; wait_c(20); endtask
    task automatic combo(int a, int b = -1);   // SELECT + a (+ b), released in reverse
        press(SEL); press(a); if (b >= 0) press(b); if (b >= 0) release_(b); release_(a); release_(SEL); wait_c(40);
    endtask
    int ks[4] = '{L, R, START, SEL};
    task automatic soft_reset(int dn[4], int up[4]);
        logic [1:0] lay0; logic [6:0] pp0; logic t0, fb0;
        lay0 = layout; pp0 = {pip_show, pip_alpha, pip_pos}; t0 = touch; fb0 = focus_bot; all4 = 0; cases++;
        foreach (dn[i]) press(dn[i]);
        wait_c(200);                        // held: the game's reset check runs once a frame
        foreach (up[i]) release_(up[i]);
        wait_c(200);
        if (!all4 || layout !== lay0 || {pip_show, pip_alpha, pip_pos} !== pp0 || touch !== t0 || focus_bot !== fb0) begin
            fails++;
            if (fails <= 6) $display("FAIL soft reset down %0d %0d %0d %0d up %0d %0d %0d %0d: all four seen %0d, layout %0d -> %0d, pip %0d -> %0d",
                dn[0], dn[1], dn[2], dn[3], up[0], up[1], up[2], up[3], all4, lay0, layout, pp0, {pip_show, pip_alpha, pip_pos});
        end
    endtask
    initial begin
        int p[24][4]; int n = 0;
        // the 24 orders of the four keys
        foreach (ks[a]) foreach (ks[b]) foreach (ks[c]) foreach (ks[d])
            if (a != b && a != c && a != d && b != c && b != d && c != d) begin p[n] = '{ks[a], ks[b], ks[c], ks[d]}; n++; end
        wait_c(4); reset = 0; wait_c(4);
        // the combos still work
        combo(R); if (layout !== 2'd1) begin fails++; $display("FAIL SELECT+R: layout %0d, want 1", layout); end
        combo(R); if (layout !== 2'd2) begin fails++; $display("FAIL SELECT+R again: layout %0d, want 2", layout); end
        combo(L); if (layout !== 2'd1) begin fails++; $display("FAIL SELECT+L: layout %0d, want 1", layout); end
        // soft resets with the layout at top only (1): SELECT + L + R would put it back to stacked
        for (int i = 0; i < 24; i++) for (int j = 0; j < 24; j += 5) soft_reset(p[i], p[j]);
        combo(L, R); if (layout !== 2'd0) begin fails++; $display("FAIL SELECT+L+R: layout %0d, want 0", layout); end
        combo(A); if (!touch) begin fails++; $display("FAIL SELECT+A: touch mode not on"); end
        combo(A); if (touch) begin fails++; $display("FAIL SELECT+A again: touch mode not off"); end
        // PiP: SELECT + the D-pad moves, SELECT + START the transparency, L + R hides; a soft reset must leave them all
        pip_on = 1; wait_c(4);
        combo(3); combo(START); if (pip_pos !== 0 || pip_alpha !== 1) begin fails++; $display("FAIL PiP SELECT+Right, SELECT+START: place %0d, step %0d, want 0 1", pip_pos, pip_alpha); end
        for (int i = 0; i < 24; i++) for (int j = 0; j < 24; j += 5) soft_reset(p[i], p[j]);
        combo(L, R); if (pip_show) begin fails++; $display("FAIL PiP SELECT+L+R: still shown"); end
        for (int i = 0; i < 24; i += 3) soft_reset(p[i], p[23 - i]);
        combo(L, R); if (!pip_show) begin fails++; $display("FAIL PiP SELECT+L+R: not shown again"); end
        // Focused Screen: each SELECT + R / SELECT + L swaps the large screen, SELECT + L + R the top one; the layout stays
        // (top only here, from SELECT + R)
        pip_on = 0; combo(R); focus_on = 1; wait_c(4);
        combo(R); if (focus_bot !== 1'b1 || layout !== 2'd1) begin fails++; $display("FAIL Focused SELECT+R: focus_bot %0d layout %0d, want 1 1", focus_bot, layout); end
        combo(R); if (focus_bot !== 1'b0) begin fails++; $display("FAIL Focused SELECT+R again: focus_bot %0d, want 0", focus_bot); end
        combo(L); if (focus_bot !== 1'b1 || layout !== 2'd1) begin fails++; $display("FAIL Focused SELECT+L: focus_bot %0d layout %0d, want 1 1", focus_bot, layout); end
        combo(L); if (focus_bot !== 1'b0) begin fails++; $display("FAIL Focused SELECT+L again: focus_bot %0d, want 0", focus_bot); end
        combo(R); if (focus_bot !== 1'b1) begin fails++; $display("FAIL Focused SELECT+R third: focus_bot %0d, want 1", focus_bot); end
        // soft resets with the bottom screen large, then with the top one: neither swaps it
        for (int i = 1; i < 24; i += 3) soft_reset(p[i], p[23 - i]);
        combo(L, R); if (focus_bot !== 1'b0 || layout !== 2'd1) begin fails++; $display("FAIL Focused SELECT+L+R: focus_bot %0d layout %0d, want 0 1", focus_bot, layout); end
        for (int i = 2; i < 24; i += 3) soft_reset(p[i], p[i]);
        combo(L, R); if (focus_bot !== 1'b0) begin fails++; $display("FAIL Focused SELECT+L+R with the top large: focus_bot %0d, want 0", focus_bot); end
        combo(L); combo(R, L); if (focus_bot !== 1'b0) begin fails++; $display("FAIL Focused SELECT+R+L: focus_bot %0d, want 0", focus_bot); end
        // Screen Toggle Off (1), and a saved 2 (the removed L3 option): nothing moves it, L3 included
        toggle = 1; wait_c(4);
        combo(R); press(L3); release_(L3); if (focus_bot !== 1'b0) begin fails++; $display("FAIL Focused Off: focus_bot %0d, want 0", focus_bot); end
        toggle = 2; wait_c(4);
        press(L3); release_(L3); combo(R); if (focus_bot !== 1'b0) begin fails++; $display("FAIL Focused saved 2: focus_bot %0d, want 0", focus_bot); end
        combo(R); press(L3); release_(L3); if (focus_bot !== 1'b0) begin fails++; $display("FAIL Focused Off: focus_bot %0d, want 0", focus_bot); end
        $display("%s: %0d soft-reset orders, %0d failures", fails == 0 ? "PASS" : "FAIL", cases, fails);
        $finish;
    end
endmodule
