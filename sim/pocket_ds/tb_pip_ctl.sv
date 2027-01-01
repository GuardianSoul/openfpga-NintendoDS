`timescale 1ns/1ps
// Picture in Picture's buttons in nds_controls FW = 1 (the maintainer 2026-12-21): SELECT + L / R swap, L + R hide, the D-pad moves
// it the way pressed, START one step more transparent (the maintainer 2026-12-24); what the game sees of them; the touch toggle with the small screen hidden.
// Focused Screen (the maintainer 2026-12-24): L + R hide and show the other screen, L / R swap also while it is hidden, the D-pad and START stay the game's.
module tb_pip_ctl;
    reg clk = 0; always #5 clk = !clk;
    reg reset = 1, frame = 0, on = 1, foc = 0; reg [15:0] keys = 0; reg [1:0] off = 0;
    wire [2:0] pos; wire [2:0] alpha; wire [1:0] layout; wire show, big, touch; wire [15:0] ds; integer bad = 0, n = 0, i, nt = 0; reg [1:0] ffs = 0; wire ff;
    nds_controls #(.FW(1)) dut (.clk, .reset, .apf_keys(keys), .apf_type(4'd1), .apf_joy(32'd0), .frame, .combo_sel(off), .gest(16'h0001), .setup_t(1'b0),
        .card(), .setup(), .cur_col(), .dpad(2'd2), .rotation(2'd0), .layout_set(2'd0), .set_new(1'b0), .pip_on(on), .focus_on(foc), .focus_bot(big),
        .pip_show(show), .pip_pos(pos), .pip_alpha(alpha), .layout, .touch, .cursor(), .pen(), .cur_x(), .cur_y(), .pen_x(), .pen_y(), .ds_keys(ds),
        .pen_take(1'b0), .io_we1(1'b0), .io_take(1'b0), .io_sel(1'b0), .io_wd(32'd0), .io_pend(), .io_r0(), .io_pen(), .ff_sel(ffs), .ff(ff));
    localparam UP = 0, DN = 1, LT = 2, RT = 3, A = 4, B = 5, X = 6, Y = 7, L = 8, R = 9, SEL = 14, START = 15;
    // the places as a 3 x 3 grid without its middle: a step goes on over the middle and stops at the edge
    integer row = 2, col = 1, r2, c2, d; reg [31:0] did = 0;
    function automatic [2:0] place(input integer r, input integer c);
        case (r * 3 + c) 0: place = 4; 1: place = 5; 2: place = 6; 3: place = 3; 5: place = 7; 6: place = 2; 7: place = 1; default: place = 0; endcase
    endfunction
    always begin repeat (400) @(posedge clk); frame <= 1; @(posedge clk); frame <= 0; end
    task w(input integer c); repeat (c) @(posedge clk); endtask
    task k(input integer b, input bit v); keys[b] = v; w(12); endtask
    task c(input integer b); k(SEL, 1); k(b, 1); k(b, 0); k(SEL, 0); w(20); endtask
    task lr; k(SEL, 1); keys[L] = 1; keys[R] = 1; w(12); keys[L] = 0; keys[R] = 0; w(12); k(SEL, 0); w(20); endtask
    task ck(input string s, input integer g, input integer e); n++; if (g !== e) begin bad++; $display("FAIL %s: %0d want %0d", s, g, e); end endtask
    initial begin
        w(20); reset = 0; w(20);
        ck("starts bottom center, opaque, shown, top large", {pos, alpha, show, big}, {3'd1, 3'd0, 1'b1, 1'b0});
        for (i = 0; i < 400; i++) begin
            d = $urandom_range(3); did[row * 3 + col > 4 ? 4 * (row * 3 + col - 1) + d : 4 * (row * 3 + col) + d] = 1;
            r2 = row + int'(d == DN) - int'(d == UP); c2 = col + int'(d == RT) - int'(d == LT);
            if (r2 == 1 && c2 == 1) begin r2 = r2 + int'(d == DN) - int'(d == UP); c2 = c2 + int'(d == RT) - int'(d == LT); end
            if (r2 < 0 || r2 > 2 || c2 < 0 || c2 > 2) begin r2 = row; c2 = col; end
            c(d); row = r2; col = c2; ck("the D-pad: the place", pos, place(row, col)); ck("... nothing else", {alpha, show, big, touch}, {3'd0, 3'b100});
        end
        ck("all 32: eight places, four ways", did, 32'hFFFFFFFF);
        c(DN); c(DN); c(RT); c(RT); ck("at bottom right", pos, 0);
        for (i = 1; i < 12; i++) begin c(START); ck("START: more transparent, round again after 100%", alpha, i % 5); ck("... still shown, its place kept", {show, pos}, {1'b1, 3'd0}); if (i == 4) begin
            c(A); ck("100%: touch as at 75%", {show, touch, alpha}, {2'b11, 3'd4}); c(A); ck("... and off again", {show, touch, alpha}, {2'b10, 3'd4}); end end
        k(SEL, 1); k(START, 1); w(3000); ck("START held: no step yet", alpha, 1); ck("... kept from the game, as SELECT", {ds[START], ds[SEL]}, 0); k(SEL, 0); w(800); ck("SELECT up first: still kept", {ds[START], ds[SEL]}, 0);
        k(START, 0); w(20); ck("START up: one step", alpha, 2); w(3000); ck("no tap of SELECT after it", ds[SEL], 0);
        k(START, 1); ck("no SELECT: START is the game's", ds[START], 1); k(START, 0); w(20); ck("... and no step", alpha, 2);
        k(SEL, 1); k(START, 1); k(L, 1); ck("one shoulder: START still kept", ds[START], 0); k(R, 1); ck("the soft reset reaches the game", {ds[START], ds[SEL], ds[L], ds[R]}, 4'hF); k(R, 0); k(L, 0); k(START, 0); k(SEL, 0); w(20); ck("... and does nothing here", {alpha, show, big, pos}, {3'd2, 1'b1, 1'b0, 3'd0});
        k(SEL, 1); k(UP, 1); w(3000); ck("held: one step", pos, 7); ck("held back from the game", ds[UP], 0); k(UP, 0); k(UP, 1); ck("pressed again: on up", pos, 6); k(UP, 0); k(SEL, 0); w(20);
        k(RT, 1); ck("no SELECT: the game's", ds[RT], 1); ck("... and no step", pos, 6); k(RT, 0);
        c(L); ck("SELECT + L: the bottom screen large", {big, pos, layout}, {1'b1, 3'd6, 2'd0}); c(R); ck("SELECT + R: back", big, 0);
        k(SEL, 1); keys[L] = 1; keys[R] = 1; w(12); keys[L] = 0; keys[R] = 0; w(12); k(SEL, 0); w(20); ck("L + R: hidden, place and size kept", {show, big, pos}, {1'b0, 1'b0, 3'd6});
        k(SEL, 1); k(RT, 1); ck("hidden: SELECT + Right the game's", ds[RT], 1); k(RT, 0); k(START, 1); ck("hidden: SELECT + START the game's", {ds[START], ds[SEL]}, 3); k(START, 0); k(SEL, 0); w(20); ck("hidden: no step", {alpha, pos}, {3'd2, 3'd6});
        c(A); ck("the touch toggle shows it", {show, touch}, 2'b11); c(A); ck("... and hides it again", {show, touch}, 2'b00);
        c(A); c(DN); ck("moved in touch mode", pos, 7); c(A); ck("moved: it stays", {show, touch}, 2'b10);
        c(L); k(SEL, 1); keys[L] = 1; keys[R] = 1; w(12); keys[L] = 0; keys[R] = 0; w(12); k(SEL, 0); w(20); c(A); ck("bottom large, top hidden: touch works, stays hidden", {show, big, touch}, 3'b011); c(A);
        k(SEL, 1); keys[L] = 1; keys[R] = 1; w(12); keys[L] = 0; keys[R] = 0; w(12); k(SEL, 0); w(20); ck("L + R: shown again", show, 1);
        off = 1; w(20); c(LT); c(START); ck("Screen Toggle Off: no step", {alpha, pos}, {3'd2, 3'd7}); off = 0;
        on = 0; w(20); k(SEL, 1); k(RT, 1); ck("PiP off: the game's", ds[RT], 1); k(RT, 0); k(SEL, 0); w(20); ck("PiP off: no step", pos, 7);
        reset = 1; w(20); reset = 0; foc = 1; w(20); ck("Focused: both screens, top large", {show, big, touch, layout}, {3'b100, 2'd0});
        c(L); ck("Focused: SELECT + L swaps", {show, big}, 2'b11); c(R); ck("Focused: SELECT + R swaps", {show, big}, 2'b10); c(R);
        k(SEL, 1); k(RT, 1); ck("Focused, both shown: SELECT + Right the game's", {ds[RT], pos}, {1'b1, 3'd1}); k(RT, 0); k(START, 1); ck("... SELECT + START too", {ds[START], ds[SEL]}, 3); k(START, 0); k(SEL, 0); w(20); ck("... no step", {pos, alpha}, {3'd1, 3'd0});
        lr; ck("Focused: L + R hides, the bottom one stays large", {show, big, layout}, {2'b01, 2'd0}); c(A); ck("... it is on screen: touch works", {show, big, touch}, 3'b011); c(A); ck("... and off, still hidden", {show, big, touch}, 3'b010);
        c(L); ck("Focused, one screen: SELECT + L swaps to the top", {show, big}, 2'b00); c(R); ck("... SELECT + R back", {show, big}, 2'b01); c(R);
        c(A); ck("... top alone: the touch toggle brings the bottom one", {show, big, touch}, 3'b101); c(A); ck("... and hides it again", {show, big, touch}, 3'b000);
        c(A); c(L); c(A); ck("... swapped meanwhile: both stay", {show, big, touch}, 3'b110); c(L); lr;
        k(SEL, 1); k(RT, 1); ck("Focused: SELECT + Right the game's", ds[RT], 1); k(RT, 0); k(START, 1); ck("Focused: SELECT + START the game's", {ds[START], ds[SEL]}, 3); k(L, 1); k(R, 1); ck("Focused: the soft reset reaches the game", {ds[START], ds[SEL], ds[L], ds[R]}, 4'hF);
        k(R, 0); k(L, 0); k(START, 0); k(SEL, 0); w(20); ck("... and does nothing here", {show, big, pos, alpha}, {2'b00, 3'd1, 3'd0});
        lr; ck("Focused: L + R shows both again", {show, big, layout}, {2'b10, 2'd0}); off = 1; w(20); lr; c(L); ck("Focused, Screen Toggle Off: nothing", {show, big}, 2'b10); off = 0; foc = 0;
        // held from before SELECT (GuardianSoul/openfpga-NintendoDS pull request 25, ollisulopuisto): the game's, and no combo; pressed anew, a combo
        on = 1; foc = 0; ffs = 0; reset = 1; w(20); reset = 0; w(900);
        k(A, 1); w(900); k(SEL, 1); w(900); ck("A held, then SELECT: still the game's, no touch", {ds[A], ds[SEL], touch}, 3'b100);
        k(L, 1); ck("... SELECT + L: L kept from the game", {ds[A], ds[L]}, 2'b10); k(L, 0); w(20); ck("... it swaps under A", {ds[A], big, touch}, 3'b110);
        k(R, 1); k(R, 0); w(20); ck("... and back, SELECT still down", {ds[A], big, touch}, 3'b100);
        keys[L] = 1; keys[R] = 1; w(12); keys[L] = 0; keys[R] = 0; w(20); ck("... SELECT + L + R hides", {ds[A], show, touch}, 3'b100); keys[L] = 1; keys[R] = 1; w(12); keys[L] = 0; keys[R] = 0; w(20); ck("... and shows again", {ds[A], show, touch}, 3'b110);
        k(A, 0); k(A, 1); w(20); ck("... A pressed anew: Touch Mode, the game doesn't see it", {ds[A], touch}, 2'b01); w(900); ck("... held on: still not", {ds[A], touch}, 2'b01); k(A, 0); k(SEL, 0); w(3000); ck("no tap of SELECT after it", ds[SEL], 0); k(SEL, 1); k(A, 1); ck("... and off", touch, 0); w(900); ck("... A held on: not the game's", {ds[A], touch}, 0); k(A, 0); k(SEL, 0); w(20);
        k(A, 1); w(900); k(SEL, 1); k(SEL, 0); w(900); ck("A through SELECT: still the game's", {ds[A], touch}, 2'b10); k(SEL, 1); w(20); ck("... and through the next one", {ds[A], touch}, 2'b10); k(A, 0); k(SEL, 0); w(3000);
        k(A, 1); w(900); k(SEL, 1); w(40000); ck("A held, SELECT alone over its window: both the game's", {ds[A], ds[SEL], touch}, 3'b110); k(SEL, 0); k(A, 0); w(3000);
        keys[A] = 1; keys[SEL] = 1; w(20); ck("A and SELECT together: Touch Mode", {ds[A], touch}, 2'b01); keys[A] = 0; keys[SEL] = 0; w(20); c(A); ck("... and off", touch, 0);
        for (i = 0; i < 40; i++) begin w($urandom_range(400)); wait (frame); w(3); keys[A] = 1; w(1); keys[SEL] = 1; w(20); if (!touch) nt++; keys[A] = 0; keys[SEL] = 0; w(20); if (touch) c(A); end
        ck("A a clock before SELECT, in one DS frame: Touch Mode every time", nt, 0);
        for (i = 0; i < 4; i++) begin
            k(i, 1); w(900); k(SEL, 1); w(900); ck("a direction held, then SELECT: still the game's, no step", {ds[i], pos}, {1'b1, 3'd1}); k(L, 1); k(L, 0); w(20); ck("... swaps under it", {ds[i], big, pos}, {2'b11, 3'd1});
            k(i, 0); k(i, 1); ck("... pressed anew: the small screen's", {ds[i], pos != 3'd1}, i == DN ? 2'b00 : 2'b01); w(900); ck("... held on: still not the game's", ds[i], 0); k(i, 0); k(SEL, 0); w(20); reset = 1; w(20); reset = 0; w(900);
        end
        k(LT, 1); w(900); k(SEL, 1); k(UP, 1); ck("Left held, SELECT + Up: only Up moves it", {ds[LT], ds[UP], pos}, {2'b10, 3'd5}); k(UP, 0); k(LT, 0); k(SEL, 0); w(20); reset = 1; w(20); reset = 0; w(900);
        for (i = B; i <= X; i++) begin k(i, 1); w(900); k(SEL, 1); w(900); ck("B, X held, then SELECT: the game's", {ds[i], ds[SEL], touch}, 3'b100); k(L, 1); k(L, 0); w(20); ck("... swaps under it", {ds[i], big}, 2'b11); k(i, 0); k(SEL, 0); w(20); c(R); end
        k(L, 1); w(900); k(SEL, 1); w(20); ck("L first, then SELECT: a combo still", ds[L], 0); k(L, 0); k(SEL, 0); w(20); ck("... it swaps", big, 1); c(R);
        // Fast Forward on SELECT + Y: Y held from before stays the game's; pressed under SELECT it runs until Y is up
        ffs = 2; w(900); k(Y, 1); w(900); k(SEL, 1); w(20); ck("Y held, then SELECT: the game's, no Fast Forward", {ds[Y], ff}, 2'b10); k(Y, 0); k(Y, 1); ck("... pressed anew: Fast Forward", {ds[Y], ff}, 2'b01);
        k(SEL, 0); w(3000); ck("... SELECT up: it goes on", {ds[Y], ds[SEL], ff}, 3'b001); k(Y, 0); w(20); ck("... until Y is up", ff, 0);
        k(A, 1); w(900); k(SEL, 1); k(Y, 1); ck("A held, SELECT + Y: Fast Forward, A the game's", {ds[A], ds[Y], ff, touch}, 4'b1010); k(Y, 0); k(SEL, 0); k(A, 0); w(20); ffs = 0;
        reset = 1; w(20); reset = 0; w(20); ck("a reset: bottom center again, solid", {alpha, pos}, 1);
        $display("%s: %0d checks, %0d wrong", bad == 0 ? "PIPCTL PASS" : "PIPCTL FAIL", n, bad); $finish;
    end
endmodule
