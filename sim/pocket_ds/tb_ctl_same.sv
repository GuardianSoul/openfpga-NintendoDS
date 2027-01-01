// The controls on two firmwares side by side: the same random pad, settings (codes 0 to 9 for the touch buttons; the first has None for each
// Blow: nothing but the button's own way and the noise may differ, blow_ok), Mark Points and
// rotation; the pen, its place, the DS's keys, the cursor and setup must be the same at every pen_take. Mark Points' help card is drawn in
// the firmware's spare time: how long each one takes from setup's start is printed, and must be within 5 %. ctl_same.py runs it
//   +fwa=HEX +fwb=HEX   +frames=N   +verilator+seed+N
`timescale 1ns/1ps
module ctl_unit #(parameter int U = 0) (input clk, input reset, input [15:0] keys, gest, input frame, pen_take, setup_t, input [1:0] dpad, rot, output ready, blow, output [39:0] o);
    wire touch, pen, su, card, cursor, c_we1, c_take, c_sel, c_pend, c_pen, rt_we; wire [2:0] col; wire [15:0] dk; wire [31:0] c_r0, wd; wire [7:0] px, py;
    nds_controls #(.FW(1)) ctl (.clk, .reset, .apf_keys(keys), .apf_type(4'h1), .apf_joy(32'h8080_8080), .frame, .combo_sel(2'd0), .setup_t, .setup(su), .card, .cur_col(col), .gest, .dpad, .rotation(rot),
        .layout_set(2'd0), .set_new(1'b0), .pip_on(1'b0), .focus_on(1'b0), .focus_bot(), .pip_show(), .pip_pos(), .pip_alpha(), .ff_sel(2'd0), .ff(), .layout(), .touch, .cursor, .pen, .cur_x(), .cur_y(), .pen_x(px), .pen_y(py),
        .ds_keys(dk), .pen_take, .io_we1(c_we1), .io_take(c_take), .io_sel(c_sel), .io_wd(wd), .io_pend(c_pend), .io_r0(c_r0), .io_pen(c_pen), .blow);
    assign o = {touch, pen, su, card, cursor, col, px, py, dk};
    wire mv, mw, mq, fs; wire [23:0] ma; wire [3:0] mb; reg mr = 0, mrv = 0, m1 = 0, m2 = 0, st = 0; reg [31:0] md = 0;
    nds_cart_scpu #(.SLOTS(24), .K1(1'b1)) cache (.clk, .reset, .start(st), .rom_size(32'h0100_0000), .ready, .fail(), .c_valid(1'b0), .c_addr(32'd0), .c_ready(), .r_valid(), .r_data(), .fc_send(fs), .fc_data(), .fc_sel(3'd0),
        .fc_slot(), .fc_busy(1'b0), .mk_valid(m2), .mk_err(3'd0), .m_valid(mv), .m_write(mw), .m_quad(mq), .m_addr(ma), .m_wdata(wd), .m_be(mb), .m_ready(mr), .m_rvalid(mrv), .m_rdata(md), .stat_clear(1'b0), .tick_ms(1'b0),
        .st_lookups(), .st_cmds(), .st_blocks(), .st_wait(), .dg_wait(), .dg_cmd(), .ctl_we1(c_we1), .ctl_take(c_take), .ctl_sel(c_sel), .ctl_pend(c_pend), .ctl_r0(c_r0), .ctl_pen(c_pen), .rtc_we(rt_we),
        .k1_q(1'b0), .k1_sel(), .k1_byte(8'd0));
    reg [31:0] mem [0:(1 << 22) - 1]; int left = 0, n = 0; reg [23:0] a = 0;
    always @(posedge clk) begin
        st <= !reset; m1 <= fs; m2 <= m1; mr <= 0; mrv <= 0;
        if (left > 0) begin mrv <= 1; md <= mem[22'(a + n)]; n++; left--; end
        else if (mv && !mr && !reset) begin mr <= 1; if (mw) begin for (int b = 0; b < 4; b++) if (mb[b]) mem[ma[21:0]][8 * b +: 8] = wd[8 * b +: 8]; end else begin a = ma; n = 0; left = mq ? 4 : 1; end end
    end
    initial begin
        string f; reg [31:0] img [0:3455];
        for (int i = 0; i < 3456; i++) img[i] = 0;
        if (!$value$plusargs(U == 0 ? "fwa=%s" : "fwb=%s", f)) $fatal(1, "firmware missing");
        $readmemh(f, img); for (int i = 0; i < (1 << 22); i++) mem[i] = 0; for (int i = 0; i < 3456; i++) mem[24'h2C_0800 + i] = img[i];
        mem[24'h2F_FC00] = 32'h3154_444E; mem[24'h2F_FC01] = 1; mem[24'h2F_FC03] = 32'h0100_0000;
    end
endmodule
module tb_ctl_same;
    reg clk = 0, reset = 1, frame = 0, pt = 0, su = 0; always #5 clk = !clk;
    reg [15:0] keys = 0, gest = 16'h0001; reg [1:0] dpad = 2, rot = 0; wire ra, rb, ba, bb; wire [39:0] oa, ob; wire [3:0] g9; wire [15:0] ga;
    for (genvar i = 0; i < 4; i++) begin : g assign g9[i] = gest[4 * i +: 4] == 9; assign ga[4 * i +: 4] = g9[i] ? 4'd0 : gest[4 * i +: 4]; end
    // Blow: held in touch mode it is heard, and the game doesn't get the button that None would give it
    wire blow_ok = !ba && bb == (oa[39] && |(oa[7:4] & g9)) && ob[7:4] == (oa[7:4] & ~(g9 & {4{oa[39]}}));
    ctl_unit #(0) a (.clk, .reset, .keys, .gest(ga), .frame, .pen_take(pt), .setup_t(su), .dpad, .rot, .ready(ra), .blow(ba), .o(oa));
    ctl_unit #(1) b (.clk, .reset, .keys, .gest, .frame, .pen_take(pt), .setup_t(su), .dpad, .rot, .ready(rb), .blow(bb), .o(ob));
    int flen = 150000;                    // clk_bus clocks a frame (a real one has 560,190; the firmware's work must fit)
    int N = 2000, errs = 0, pens = 0, sus = 0, moves = 0, touches = 0, blows = 0; int seen [0:9]; reg [15:0] lp = 0;
    // the card's time, in clocks from setup's start (or its last hiding) to its showing
    longint ca = 0, cb = 0, ta = 0, tb = 0, wa = 0, wb = 0; int na = 0, nb = 0; reg pa = 0, pb = 0;
    int since = 0, la = 0, lb = 0;            // the latest of the firmware's writes in a frame
    always @(posedge clk) begin
        since <= frame ? 0 : since + 1; if (a.c_we1 && since > la) la = since; if (b.c_we1 && since > lb) lb = since;
        ca <= oa[37] && !oa[36] ? ca + 1 : 0; cb <= ob[37] && !ob[36] ? cb + 1 : 0; pa <= oa[36]; pb <= ob[36];
        if (oa[36] && !pa) begin ta += ca; na++; if (ca > wa) wa = ca; end
        if (ob[36] && !pb) begin tb += cb; nb++; if (cb > wb) wb = cb; end
    end
    initial begin
        void'($value$plusargs("frames=%d", N)); void'($value$plusargs("flen=%d", flen)); for (int i = 0; i < 10; i++) seen[i] = 0;
        repeat (10) @(posedge clk); reset = 0; wait (ra && rb);
        for (int f = 0; f < N; f++) begin
            // touch mode on early and now and then switched; a button changes every few frames; settings now and then
            if (f == 40 || $urandom_range(400 - 1, 0) == 0) keys = 16'h4010; else if (keys[14]) keys = 0;
            else if ($urandom_range(3 - 1, 0) == 0) keys[$urandom_range(7, 0)] = $urandom_range(5 - 1, 0) < 2;
            if (keys[14] == 0 && $urandom_range(12 - 1, 0) == 0) keys[7:4] = 4'($urandom);          // (two buttons in one frame: the first one's gesture)
            if ($urandom_range(60 - 1, 0) == 0) keys[15] = 1; else keys[15] = 0;
            if ($urandom_range(40 - 1, 0) == 0) gest[4 * $urandom_range(3, 0) +: 4] = 4'($urandom_range(9, 0));
            if ($urandom_range(100 - 1, 0) == 0) dpad = 2'($urandom); if ($urandom_range(150 - 1, 0) == 0) rot = 2'($urandom_range(2, 0));
            if (f > 200 && $urandom_range(80 - 1, 0) == 0) su = !su;
            @(posedge clk) frame <= 1; @(posedge clk) frame <= 0; repeat (flen) @(posedge clk);
            @(posedge clk) pt <= 1; @(posedge clk) pt <= 0; repeat (20) @(posedge clk);
            if ({oa[39:37], oa[35:8], oa[3:0]} !== {ob[39:37], ob[35:8], ob[3:0]} || blow_ok !== 1'b1) begin errs++; if (errs < 4) $display("ERROR frame %0d: %h, %h blow %b (settings %h keys %h)", f, oa, ob, bb, gest, keys); end
            blows += bb; touches += oa[39]; pens += oa[38]; sus += oa[37]; if (oa[38] && oa[31:16] != lp) moves++; lp = oa[31:16];
            if (oa[38]) for (int i = 0; i < 4; i++) if (keys[4 + i]) seen[gest[4 * i +: 4]]++;
        end
        if (blows < N / 50) begin errs++; $display("ERROR blown only %0d frames", blows); end
        $display("help card: %0d and %0d drawn, %0d and %0d clocks on average, at most %0d and %0d", na, nb, na ? ta / na : 0, nb ? tb / nb : 0, wa, wb);
        $display("the firmware's write: at most %0d and %0d clocks after the frame", la, lb);
        if (na != nb || tb * 100 > ta * 105) begin errs++; $display("ERROR the help card"); end
        $display("SAME %s: %0d frames, touch mode %0d, pen down %0d, moved %0d, setup %0d, blow %0d; pen with codes 1-8 held %0d %0d %0d %0d %0d %0d %0d %0d; %0d errors", errs == 0 ? "PASS" : "FAIL", N, touches, pens, moves, sus, blows,
            seen[1], seen[2], seen[3], seen[4], seen[5], seen[6], seen[7], seen[8], errs); $finish;
    end
endmodule
