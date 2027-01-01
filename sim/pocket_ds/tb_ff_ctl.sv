`timescale 1ns/1ps
// Fast Forward's shortcut (sim/pocket_ds/ff_ctl_test.py). Part 1: nds_controls against the version before it (old_*), the setting Off,
// random buttons (B, X and Y never under SELECT: what changed), controllers and settings: every output equal on every clock, and no fast forward. Part 2: the setting on Toggle or
// Hold: what switches it, what the game sees of Y and SELECT, the soft reset, Picture in Picture's shortcuts beside it, SELECT + A, X and B.
module tb_ff_ctl;
    reg clk = 0; always #5 clk = !clk;
    reg reset = 1, frame = 0; reg [15:0] keys = 0; reg [3:0] typ = 1; reg [31:0] joy = 32'h80808080;
    reg [1:0] off = 0, dpad = 2, rot = 0; reg [1:0] sel = 0; reg [15:0] gest = 16'h0001; reg pip = 0, foc = 0, we = 0, take = 0, iosel = 0, pt = 0; reg [31:0] wd = 0;
    // (and a face button or direction from before SELECT, the game's since 2026-12-31, is up while SELECT is down: tb_pip_ctl has those)
    reg [7:0] pre = 0; always @(posedge clk) pre <= keys[14] ? pre & keys[7:0] : keys[7:0];
    reg eq = 1; wire [15:0] kk = eq && keys[14] ? keys & ~{8'd0, pre} & ~(off[1] ? 16'h00F0 : 16'h00E0) : keys;     // (part 1: B, X and Y, and A with Touch Toggle Off, mean something else under SELECT now)
    integer n = 0, bad = 0, eqc = 0, i, k, ons = 0;
`define P(o) .clk, .reset, .frame, .apf_keys(kk), .apf_type(typ), .apf_joy(joy), .combo_sel(off), .gest, .setup_t(1'b0), .dpad, .rotation(rot), .layout_set(2'd0), .set_new(1'b0), \
        .pip_on(pip), .focus_on(foc && !pip), .pen_take(pt), .io_we1(we), .io_take(take), .io_sel(iosel), .io_wd(wd), \
        .card(o[0]), .setup(o[1]), .cur_col(o[4:2]), .focus_bot(o[5]), .pip_show(o[6]), .pip_pos(o[9:7]), .pip_alpha(o[12:10]), .layout(o[14:13]), .touch(o[15]), .cursor(o[16]), \
        .pen(o[17]), .cur_x(o[25:18]), .cur_y(o[33:26]), .pen_x(o[41:34]), .pen_y(o[49:42]), .ds_keys(o[65:50]), .io_pend(o[66]), .io_r0(o[98:67]), .io_pen(o[99])
    wire [99:0] a, b; wire ff;
    old_nds_controls #(.FW(1)) old (`P(a));
    nds_controls #(.FW(1)) dut (`P(b), .ff_sel(sel), .ff);
    wire [15:0] ds = b[65:50]; wire [2:0] alpha = b[12:10];
    always @(posedge clk) if (!reset && eq) begin
        eqc++; if (a !== b || ff) begin bad++; if (bad < 6) $display("ERROR the controls differ with Fast Forward off: keys %h pip %b, %h, ff %b", keys, pip, a ^ b, ff); end
    end
    integer fc = 0; always @(posedge clk) begin fc <= fc == 399 ? 0 : fc + 1; frame <= fc == 399; pt <= fc == 60; take <= fc == 20; end
    localparam UP = 0, DN = 1, A = 4, B = 5, X = 6, Y = 7, L = 8, R = 9, R2 = 11, SEL = 14, ST = 15;
    reg [15:0] seen = 0; always @(posedge clk) seen <= seen | (ds & ~16'h3C00);     // what the game has seen (L2, R2, L3 and R3 are no DS buttons: core_top_ds takes twelve)
    task w(input integer c); repeat (c) @(posedge clk); endtask
    task d(input integer x); keys[x] = 1; w(12); endtask
    task u(input integer x); keys[x] = 0; w(12); endtask
    task ck(input string s, input integer g, input integer e); n++; if (g !== e) begin bad++; $display("ERROR %s: %0d, want %0d", s, g, e); end endtask
    task clean; w(800); seen = 0; w(2); endtask
    initial begin
        w(20); reset = 0;
        for (i = 0; i < 60000; i++) begin
            w(1 + $urandom % 40);
            k = $urandom % 20;
            if (k < 13) keys[$urandom % 16] = $urandom;
            else if (k < 16) keys[14 + $urandom % 2] = $urandom;
            else if (k == 16) keys = $urandom % 4 == 0 ? 16'hC300 : 0;                        // (the soft reset)
            else if (k == 17) begin we = 1; wd = $urandom; w(1); we = 0; end
            else if (k == 18) begin joy = $urandom; typ = $urandom % 3 + 1; end
            else if ($urandom % 30 == 0) begin pip = $urandom; foc = $urandom; off = $urandom % 4; dpad = $urandom; rot = $urandom % 3; gest = $urandom & 16'h7777; iosel = $urandom; end
        end
        eq = 0; reset = 1; w(20); reset = 0; keys = 0; typ = 1; pip = 0; foc = 0; off = 0; dpad = 0; rot = 0; w(4000);
        // Toggle, in the stacked screens, then in Picture in Picture; with the Toggles of the screens and the touch off too
        for (i = 0; i < 3; i++) begin
            sel = 1; pip = i == 1; off = i == 2 ? 3 : 0; w(50); clean(); k = alpha;
            ck("starts off", ff, 0);
            d(SEL); d(Y); ck("Y down: on", ff, 1); u(Y); ck("Y up: stays", ff, 1); u(SEL); w(2000); ck("stays on", ff, 1); ck("nothing for the game", seen, 0);
            d(SEL); d(Y); u(SEL); w(900); ck("SELECT up first: off", ff, 0); u(Y); w(2000); ck("nothing for the game", seen, 0); ck("no touch mode", b[15], 0);
            d(Y); w(900); ck("Y alone is the game's", {ff, seen}, 17'h00080); d(SEL); w(900); ck("Y held, then SELECT: not switched", ff, 0); u(SEL); u(Y); w(100); ck("... nor after", ff, 0); clean();
            d(L); d(R); d(ST); d(SEL); w(60); ck("soft reset: the game's", {ff, ds[ST], ds[SEL], ds[L], ds[R]}, 5'b01111); keys = 0; w(100); ck("... not switched", ff, 0); clean();
            typ = 3; d(R2); ck("a docked R2: on", ff, 1); u(R2); ck("... stays", ff, 1); d(R2); u(R2); ck("... off", ff, 0); typ = 1; ck("nothing for the game", seen, 0);
            // Picture in Picture's own shortcuts beside it
            k = alpha; d(SEL); d(ST); u(ST); u(SEL); w(60); ck("SELECT + START: the transparency there, no fast forward", {ff, alpha != k}, i == 1); clean();
            if (i == 1) begin k = b[9:7]; d(SEL); d(UP); u(UP); u(SEL); w(60); if (b[9:7] == k) begin d(SEL); d(DN); u(DN); u(SEL); w(60); end ck("SELECT + Up or Down moves the small screen", b[9:7] != k, 1); clean(); end
            d(SEL); d(Y); u(Y); u(SEL); ck("on", ff, 1); sel = 0; w(3); ck("the setting Off: off", ff, 0); sel = 1; w(3); ck("... and stays so", ff, 0);
            if (i != 1) begin d(SEL); d(ST); w(60); ck("SELECT + START is the game's outside Picture in Picture", ds[ST], 1); keys = 0; w(100); clean(); end
            // the free buttons: with SELECT at once
            d(SEL); d(X); w(30); ck("SELECT + X is the game's, at once", {ds[SEL], ds[X], ds[B], b[15], ff}, 5'b11000); keys = 0; w(100); clean();
            d(SEL); d(B); w(30); ck("SELECT + B too", {ds[SEL], ds[X], ds[B], b[15], ff}, 5'b10100); keys = 0; w(100); clean();
            d(X); d(SEL); w(30); ck("X held from before: SELECT waits", {ds[SEL], ds[X]}, 2'b01); keys = 0; w(6000); clean();
            sel = 0; w(5); d(SEL); d(Y); w(30); ck("Fast Forward Off: SELECT + Y is the game's, at once", {ds[SEL], ds[Y], ff}, 3'b110); keys = 0; w(100); clean();
            // SELECT + A: touch mode (Touch Toggle Off: the game's)
            d(SEL); d(A); w(30); ck("SELECT + A: touch mode, or the game's", {b[15], ds[SEL], ds[A]}, i == 2 ? 3'b011 : 3'b100); u(A); u(SEL); w(60); clean();
            if (i != 2) begin d(SEL); d(A); u(A); u(SEL); w(60); ck("... and off again", b[15], 0); ck("nothing for the game", seen, 0); end
            sel = 2; w(50); clean();
            d(SEL); d(Y); ck("Hold: on with Y", ff, 1); u(SEL); w(2000); ck("... without SELECT too", ff, 1); u(Y); ck("... off with Y up", ff, 0); w(2000); ck("nothing for the game", seen, 0);
            d(SEL); d(Y); u(Y); ck("off, SELECT still down", ff, 0); d(Y); ck("... and on again", ff, 1); u(Y); u(SEL); ck("off", ff, 0);
            d(R2); w(500); ck("a docked R2: on", ff, 1); u(R2); ck("... off", ff, 0);
            clean(); d(SEL); w(1500); u(SEL); w(5000); ck("a tap of SELECT is the game's", seen, 16'h4000);
        end
        $display("%s: %0d clocks equal with it off, %0d checks, %0d errors", bad == 0 ? "FFCTL PASS" : "FFCTL FAIL", eqc, n, bad); $finish;
    end
endmodule
