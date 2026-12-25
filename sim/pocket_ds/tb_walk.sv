// Directed test of the touch controls with the REAL firmware (sw/scpu/cache.c on SERV inside nds_cart_scpu) against
// nds_controls FW = 1: Mark Points (the walk, its points' file), the points in play,
// the gestures, and that the pen changes only at pen_take. walk_test.py runs it, also with planted bugs.
//   +fw=HEX (SERV's image, words)   +verilator+seed+N   +slow=N (extra clocks an SDRAM word)
`timescale 1ns/1ps
module tb_walk;
    reg clk = 0, reset = 1;
    always #5 clk = !clk;
    reg [15:0] keys = 0;
    reg [3:0] ctype = 4'h1;
    reg [31:0] joy = 32'h8080_8080;
    reg frame = 0;
    reg [1:0] csel = 0, rot = 0;
    reg pen_take = 0;
    reg setup_t = 0;                       // Touch: Mark Points, the menu's check
    reg [15:0] gest = 16'h0001;            // {Y,X,B,A} 4 bits each: A = Touch (1), the rest None (0)
    reg [1:0] dpad = 2'd2;                 // Normal: 3 px/frame
    wire [2:0] cur_col;
    wire [1:0] layout;
    wire touch, cursor, pen;
    wire [7:0] px, py;
    wire [15:0] ds_keys;
    wire tp_setup, tp_card;
    wire c_we1, c_take, c_sel, c_pend, c_pen;
    wire [31:0] c_r0, m_wdata;
    nds_controls #(.FW(1)) dut (.clk, .reset, .apf_keys(keys), .apf_type(ctype), .apf_joy(joy), .frame,
        .combo_sel(csel), .setup_t, .setup(tp_setup), .card(tp_card), .cur_col,
        .gest, .dpad, .rotation(rot), .layout_set(2'd0), .set_new(1'b0),
        .pip_on(1'b0), .focus_on(1'b0), .focus_bot(), .pip_show(), .pip_pos(), .pip_alpha(),
        .layout, .touch, .cursor, .pen, .cur_x(), .cur_y(), .pen_x(px), .pen_y(py), .ds_keys, .pen_take,
        .io_we1(c_we1), .io_take(c_take), .io_sel(c_sel), .io_wd(m_wdata), .io_pend(c_pend), .io_r0(c_r0), .io_pen(c_pen));

    // ---- the ROM cache with SERV, its SDRAM, APF host (no client: the controls alone) ----
    localparam [31:0] ROM = 32'h0800_0000;   // 128 MiB: blocks 64 MiB apart differ only in their number's top bits
    localparam [23:0] FW_W = 24'h2C_0800, NDT_W = 24'h30_0000 - 24'h400;
    wire ready, fail, c_ready, r_valid, fc_send, m_valid, m_write, m_quad, dg_wait;
    wire [31:0] r_data;
    wire [119:0] fc_data;
    wire [13:0] fc_slot;
    wire [23:0] m_addr;
    wire [3:0] m_be;
    reg start = 0, c_valid = 0, fc_busy = 0, mk_valid = 0, m_ready = 0, m_rvalid = 0;
    reg [31:0] c_addr = 0, m_rdata = 0;
    nds_cart_scpu #(.SLOTS(24)) cache (.clk, .reset, .start, .rom_size(ROM), .ready, .fail,
        .c_valid, .c_addr, .c_ready, .r_valid, .r_data, .fc_send, .fc_data, .fc_sel(3'd0), .fc_slot, .fc_busy,
        .mk_valid, .mk_err(3'd0), .m_valid, .m_write, .m_quad, .m_addr, .m_wdata, .m_be, .m_ready, .m_rvalid,
        .m_rdata, .stat_clear(1'b0), .tick_ms(1'b0), .st_lookups(), .st_cmds(), .st_blocks(), .st_wait(),
        .dg_wait, .dg_cmd(), .ctl_we1(c_we1), .ctl_take(c_take), .ctl_sel(c_sel), .ctl_pend(c_pend),
        .ctl_r0(c_sel ? c_r0 | {rt_r, 23'd0} : c_r0), .ctl_pen(c_pen), .rtc_we(rt_we));
    // the DS's clock, its calendar in the same firmware (a game at it in part 0)
    wire rt_we;
    reg rt_req = 0;
    reg [7:0] rt_d = 0;
    wire [31:0] rt_q;
    task rtw(input [7:0] v); @(posedge clk) begin rt_d <= v; rt_req <= 1; end @(posedge clk) rt_req <= 0; repeat (8) @(posedge clk); endtask
    task rts(input [7:0] b); for (int i = 0; i < 8; i++) begin rtw({7'b0001010, b[i]}); rtw({7'b0001011, b[i]}); end endtask
    task rtr(output [7:0] b); for (int i = 0; i < 8; i++) begin rtw(8'h04); b[i] = rt_q[0]; rtw(8'h06); end endtask
    task rt_read(output [55:0] t);
        logic [7:0] b;
        rtw(8'h02); rtw(8'h06); rts(8'hA6);
        for (int i = 0; i < 7; i++) begin rtr(b); t = {t[47:0], b}; end
        rtw(8'h02);
    endtask
    wire [8:0] rt_r;
    nds_rtc_fw u_rtc (.clk, .rst(reset), .io_req(rt_req), .io_we(rt_req), .io_be(4'd1), .io_wdata({24'd0, rt_d}), .io_rdata(rt_q),
        .fw_we(rt_we), .fw_d(m_wdata[15:0]), .fw_r(rt_r));
    bit [31:0] mem [bit [23:0]];
    function automatic [31:0] rd(input [23:0] a); rd = mem.exists(a) ? mem[a] : 32'd0; endfunction
    int slow = 0;
    int left = 0, lat = 0, mwait = -1, mn = 0;
    reg [23:0] ma = 0;
    always @(posedge clk) begin
        m_ready <= 0; m_rvalid <= 0;
        if (reset) begin left = 0; mwait = -1; end
        else begin
            if (left > 0) begin
                if (lat > 0) lat--;
                else begin m_rvalid <= 1; m_rdata <= rd(ma + mn); mn++; left--; end
            end
            if (m_valid && left == 0 && !m_ready) begin
                if (mwait < 0) mwait = $urandom % 4;
                if (mwait-- == 0) begin
                    m_ready <= 1; mwait = -1;
                    if (m_write) begin
                        automatic reg [31:0] o = rd(m_addr);
                        for (int b = 0; b < 4; b++) if (m_be[b]) o[8 * b +: 8] = m_wdata[8 * b +: 8];
                        mem[m_addr] = o;
                    end else begin ma = m_addr; mn = 0; left = m_quad ? 4 : 1; lat = 1 + slow + $urandom % 4; end
                end
            end
        end
    end
    // the APF host: busy a few clocks, the marker after 0.2-30% of a frame
    int mk_at = -1, busy_n = 0;
    always @(posedge clk) begin
        mk_valid <= 0;
        if (busy_n > 0) busy_n--;
        fc_busy <= busy_n > 0;
        if (mk_at > 0) mk_at--; else if (mk_at == 0) begin mk_valid <= 1; mk_at = -1; end
        if (fc_send) begin busy_n = 3 + $urandom % 6; mk_at = 100 + $urandom % 15000; end
        if (reset) begin mk_at = -1; busy_n = 0; end
    end

    int cmds = 0;
    always @(posedge clk) if (fc_send) cmds++;
    integer errors = 0, ax, ay, bx, by;
    string plusarg;
    task automatic check(input string what, input integer got, input integer want);
        if (got !== want) begin $display("ERROR %s: got %0d, expected %0d", what, got, want); errors++; end
    endtask
    // the pen and its point change only on the clock after pen_take, and how late the firmware's write is
    reg [16:0] pen_w = 0;
    reg take_q = 0;
    int since = 0, late = 0;
    always @(posedge clk) begin
        take_q <= pen_take; pen_w <= {pen, px, py};
        if (!reset && pen_w != {pen, px, py} && !take_q && errors < 20) begin $display("ERROR the pen changed away from pen_take"); errors++; end
        since <= frame ? 0 : since + 1;
        if (c_we1 && since > late) late = since;
    end
    // a frame: its pulse, the firmware, pen_take, the rest
    // the crosses drawn since `seen` was cleared, by colour, and where each was last
    int seen = 0;
    reg [15:0] at [0:7];
    task automatic crosses(input string what, input integer want, input integer n = 8);
        seen = 0; frames(n); check({what, ": the crosses (a bit a colour)"}, seen, want);
    endtask
    task automatic frames(input integer n);
        repeat (n) begin
            repeat (10) @(posedge clk);   // (the pad's synchronisers)
            @(posedge clk) frame <= 1; @(posedge clk) frame <= 0; repeat (120000) @(posedge clk);
            @(posedge clk) pen_take <= 1; @(posedge clk) pen_take <= 0; repeat (50) @(posedge clk);
            seen |= 1 << cur_col; at[cur_col] = {py, px};
        end
    endtask
    // setup's picture (the firmware's, MARK_W): the card at an edge (0 none, 1 top, 2 bottom) asking for a button, the
    // points marked so far with their letters, and nothing else in it
    localparam [23:0] MK = 24'h38_0000;
    function automatic [15:0] mpx(input integer x, y); mpx = 16'(mem[MK + y * 128 + x / 2] >> (x % 2 * 16)); endfunction
    function automatic int inked(input integer x, y, w, input [15:0] c);
        inked = 0; for (int j = 0; j < 9; j++) for (int i = 0; i < w; i++) inked += mpx(x + i, y + j) == c;
    endfunction
    reg [15:0] colr [0:3] = '{16'hF820, 16'hFFE0, 16'h053F, 16'h07E0};
    int dots [0:3] = '{18, 20, 13, 11};       // the letters' pixels in the font
    task automatic picture(input string what, input integer edge_, btn, input [15:0] pt [0:3]);
        int n = 0, want = edge_ != 0 ? 128 * 9 : 0, x, y;
        for (int i = 0; i < 256 * 192; i++) n += mem[MK + i / 2][16 * (i % 2) + 5];
        for (int b = 0; b < 4; b++) if (pt[b] != 16'hFFFF) begin
            x = pt[b][7:0]; y = pt[b][15:8]; want += 81;
            check({what, ": a point's letter in its colour"}, inked(x - 4, y - 4, 9, colr[b]), dots[b]);
            check({what, ": on black"}, inked(x - 4, y - 4, 9, 16'h0020), 81 - dots[b]);
        end
        check({what, ": nothing else in the picture"}, n, want);
        if (edge_ != 0) check({what, ": the card's button"}, inked(64, edge_ == 2 ? 183 : 0, 128, colr[btn]), dots[btn]);
    endtask
    localparam K_UP = 0, K_DOWN = 1, K_LEFT = 2, K_RIGHT = 3, K_A = 4, K_B = 5, K_X = 6, K_Y = 7, K_R = 9, K_SEL = 14, K_START = 15;
    task automatic hold(input integer k, input integer n); keys[k] = 1; frames(n); keys[k] = 0; frames(1); endtask
    task automatic combo(input integer k);
        keys[K_SEL] = 1; frames(1); keys[k] = 1; frames(1); keys[k] = 0; frames(1); keys[K_SEL] = 0; frames(2);
    endtask
    task automatic rom_read(input [31:0] a);          // the cartridge reads its ROM
        c_addr = a; c_valid = 1; @(posedge clk); while (!c_ready) @(posedge clk);
        c_valid = 0; while (!r_valid) @(posedge clk); repeat (20) @(posedge clk);
    endtask
    localparam [23:0] PTS = 24'h0E_0000;
    task automatic pts_file(input [15:0] a, b, x, y);
        mem[PTS] = 32'h3150_5444; mem[PTS + 1] = {b, a}; mem[PTS + 2] = {y, x};
        mem[PTS + 3] = 32'h3150_5444 ^ {b, a} ^ {y, x};
    endtask
    reg late_on = 0;
    task automatic setup_again(); setup_t = 0; frames(2); check("off: no setup", tp_setup, 0); setup_t = 1; frames(2); endtask
    task automatic boot();                   // a launch or a restart
        reset = 1; keys = 0; repeat (8) @(posedge clk);
        mem[NDT_W] = 32'h3154444E; mem[NDT_W + 1] = 1; mem[NDT_W + 3] = ROM;   // the plugin's table: no start-up scan
        reset = 0; start = 1;
        wait (ready);
        frames(5); if (late_on) setup_t = 1;     // (the saved setting written after the firmware's start)
        frames(30); check("launch: no setup", tp_setup, 0); check("launch: touch off", touch, 0);
        combo(K_A);                       check("touch mode on", touch, 1);
    endtask
    task automatic tap(input string what, input integer k, input integer x, input integer y);
        keys[k] = 1; frames(1);
        check({what, ": pen down"}, pen, 1); check({what, ": x"}, px, x); check({what, ": y"}, py, y);
        keys[k] = 0; frames(2);
        check({what, ": pen up"}, pen, 0);
    endtask

    initial begin
        reg [31:0] img [0:3071];
        for (int i = 0; i < 3072; i++) img[i] = 0;
        if (!$value$plusargs("fw=%s", plusarg)) $fatal(1, "+fw= missing");
        void'($value$plusargs("slow=%d", slow));
        $readmemh(plusarg, img);
        for (int i = 0; i < 3072; i++) mem[FW_W + i] = img[i];
        for (int i = 0; i < 4; i++) mem[PTS + i] = $urandom;     // no file: SDRAM as it powers up

        for (int i = 0; i < 24576; i++) mem[MK + i] = $urandom;

        // ---- 1. a first launch, no points file: every button at the cursor
        boot();
        // ---- 0. the DS's clock: the boot program's date, then midnight at the century's end, counted in frames
        begin
            logic [55:0] t;
            rtw(8'h02); rtw(8'h06); rts(8'h26); rts(8'h26); rts(8'h10); rts(8'h23); rts(8'h05); rts(8'h00); rts(8'h12); rts(8'h00); rtw(8'h02);
            rt_read(t); $display("clock: right after the write %h", t);
            check("clock: written date, at once", t == 56'h26_10_23_05_00_12_00, 1);
            frames(3); rt_read(t); $display("clock: three frames on     %h", t);
            check("clock: written date, published", t[55:4] == 52'h26_10_23_05_00_12_0 && t[3:0] < 2, 1);
            rtw(8'h02); rtw(8'h06); rts(8'h26); rts(8'h99); rts(8'h12); rts(8'h31); rts(8'h05); rts(8'h23); rts(8'h59); rts(8'h58); rtw(8'h02);
            frames(240); rt_read(t); $display("clock: 240 frames on       %h", t);
            check("clock: past midnight and the century", t[55:8] == 48'h00_01_01_06_00_00 && (t[7:0] == 2 || t[7:0] == 3), 1);
        end
        tap("no file: the cursor", K_A, 128, 96);

        // ---- 2. setup asks for every button that isn't None (here B, X, Y), and keeps the game out
        gest = 16'h1110; dpad = 2'd0;     // D-Pad Cursor None: setup still moves the cursor
        combo(K_A);                       check("touch mode off", touch, 0);
        setup_t = 1; frames(2);
        check("setup runs", tp_setup, 1); check("setup: touch mode on", touch, 1); crosses("B is asked for", 1 << 3);
        ax = 0; while (!tp_card && ax < 200) begin frames(1); ax++; end
        check("setup: the help card", tp_card, 1); $display("the help card: drawn after %0d clocks", ax * 60060);
        picture("B asked for", 2, 1, '{16'hFFFF, 16'hFFFF, 16'hFFFF, 16'hFFFF});
        keys[K_RIGHT] = 1; frames(5);
        check("setup with D-Pad Cursor None: the D-pad stays out of the game", ds_keys[3:0], 0);
        keys[K_RIGHT] = 0; frames(2);     check("setup with D-Pad Cursor None: the cursor moves", px, 128 + 15);
        check("setup: no contact", pen, 0); check("setup: the cross shows", cursor, 1);
        keys[K_A] = 1; frames(2);         check("setup: A kept from the game", ds_keys[K_A], 0);
        crosses("setup: A is not asked for", 1 << 3); keys[K_A] = 0; frames(1);
        hold(K_B, 2); hold(K_DOWN, 24);   crosses("X is asked for: its cursor alone, steady", 1 << 4);
        check("the cursor is X's", at[4], {8'd168, 8'd143});
        check("the cross still shows", cursor, 1); frames(60); check("the picture still shows", tp_card, 1);
        picture("X asked for, the card at the top", 1, 2, '{16'hFFFF, {8'd96, 8'd143}, 16'hFFFF, 16'hFFFF});
        check("setup: still no contact", pen, 0);
        hold(K_UP, 20); hold(K_X, 2); hold(K_LEFT, 20);
        crosses("Y is asked for: its cursor alone", 1 << 5);
        check("the cursor is Y's", at[5], {8'd108, 8'd83});
        frames(60); picture("Y asked for, two marked", 2, 3, '{16'hFFFF, {8'd96, 8'd143}, {8'd108, 8'd143}, 16'hFFFF});
        if ($value$plusargs("card=%s", plusarg)) $writememh(plusarg, mem, 24'h38_0000, 24'h38_5FFF);
        keys[K_Y] = 1; frames(60);        crosses("after the last: a white cross", 1 << 0); check("the picture still shows", tp_card, 1);
        picture("after the last: all the points, no card", 0, 0, '{16'hFFFF, {8'd96, 8'd143}, {8'd108, 8'd143}, {8'd108, 8'd83}});
        frames(80);        check("the last press: setup until it is released", tp_setup, 1);
        check("the last press stays out of the game", ds_keys[K_Y], 0);
        keys[K_Y] = 0; frames(2);         check("setup ends", tp_setup, 0); check("no help card", tp_card, 0); check("touch mode stays", touch, 1);
        dpad = 2'd2; gest = 16'h1111;
        hold(K_UP, 10);                   // the cursor: (143 - 60, 108 - 30)
        tap("B's point", K_B, 143, 96); tap("X's point", K_X, 143, 108); tap("Y's point", K_Y, 83, 108);
        tap("A was None: the cursor", K_A, 83, 78);

        // ---- 3. again, now with A: all four are asked for again
        setup_again();                    check("again: setup", tp_setup, 1); crosses("A is asked for, the old points are gone", 1 << 2);
        hold(K_A, 2); hold(K_RIGHT, 1);
        check("after A: still setup", tp_setup, 1); crosses("then B again", 1 << 3);
        ax = 0; while (!tp_card && ax < 300) begin frames(1); ax++; end
        frames(60); picture("again, A marked: the old points are not shown", 1 + (py < 160), 1, '{{8'd78, 8'd83}, 16'hFFFF, 16'hFFFF, 16'hFFFF});
        hold(K_B, 2); hold(K_RIGHT, 1); hold(K_X, 2); hold(K_RIGHT, 1); hold(K_Y, 2);
        check("after the last: the points show", tp_setup, 1); crosses("a white cross", 1 << 0);
        frames(110);                      check("again: setup ends", tp_setup, 0);
        hold(K_DOWN, 10);
        tap("A's", K_A, 83, 78); tap("B's", K_B, 86, 78); tap("X's", K_X, 89, 78); tap("Y's", K_Y, 92, 78);

        // ---- 4. a restart or another game: the points stay and no setup, also when the saved On comes late
        repeat (2) begin
            boot();
            tap("restart: A's", K_A, 83, 78); tap("restart: Y's", K_Y, 92, 78);
            reset = 1; setup_t = 0; late_on = 1;
        end
        late_on = 0; setup_t = 1;

        // ---- 5. START: no point for the button asked for, and not for the game
        boot(); hold(K_RIGHT, 4);         // the cursor: (140, 96)
        setup_again();
        keys[K_START] = 1; frames(3);     check("START kept from the game in setup", ds_keys[K_START], 0);
        check("START: one button", tp_setup, 1);
        keys[K_START] = 0; frames(2);     crosses("START: B is asked for, A has no point", 1 << 3);
        hold(K_B, 2);                     crosses("then X", 1 << 4);
        combo(K_R);                       check("SELECT + R: setup cancelled", tp_setup, 0); check("SELECT + R: next layout", layout, 1);
        combo(K_R); frames(4);            check("cancelled setup stays off", tp_setup, 0);
        keys[K_START] = 1; frames(1);     check("START reaches the game again", ds_keys[K_START], 1);
        keys[K_START] = 0; frames(1);
        tap("START: A taps the cursor", K_A, 140, 96); hold(K_LEFT, 5);
        tap("cancelled: B keeps its point", K_B, 140, 96); tap("cancelled: X has none", K_X, 125, 96);
        check("the file: A none, B's", mem[PTS + 1], {8'd96, 8'd140, 16'hFFFF});
        setup_t = 0; frames(2);           check("off: no setup", tp_setup, 0);
        tap("off: B's point is gone", K_B, 125, 96);
        boot();                           tap("off, then a restart: still gone", K_B, 128, 96);
        setup_t = 1; frames(2);           check("on: setup", tp_setup, 1);
        setup_t = 0; frames(2);           check("off during setup ends it", tp_setup, 0);

        // ---- 5b. the setting Off with points in the file (marked with another core: the file is every core's): not used,
        // kept in the file, and On starts setup at once (the maintainer on hardware, 2026-12-17: Off, the points worked; On did nothing)
        pts_file({8'd100, 8'd60}, {8'd90, 8'd200}, {8'd50, 8'd20}, {8'd150, 8'd220}); setup_t = 0;
        boot();                           tap("Off at launch: A taps the cursor", K_A, 128, 96);
        tap("Off at launch: Y taps the cursor", K_Y, 128, 96);
        check("Off at launch: the file stays", mem[PTS], 32'h3150_5444);
        frames(200); setup_t = 1; frames(2); check("On with points in the file: setup", tp_setup, 1);
        frames(60);                       check("... without the old points", mem[PTS], 0);
        ax = 0; while (!tp_card && ax < 300) begin frames(1); ax++; end
        picture("On with points in the file: none is shown", 2, 0, '{16'hFFFF, 16'hFFFF, 16'hFFFF, 16'hFFFF});
        hold(K_A, 2); hold(K_RIGHT, 1); hold(K_B, 2); hold(K_X, 2); hold(K_Y, 2); frames(110);
        check("... setup ends", tp_setup, 0); hold(K_DOWN, 10); tap("... A's new point", K_A, 128, 96);
        setup_t = 0; frames(2);

        // ---- 6. a gesture starts at its button's point; one taking over lifts the pen first; a turned swipe
        gest = 16'h8732;                  // A Circle, B Big Circle, X Swipe Right, Y Rub
        pts_file({8'd100, 8'd60}, {8'd90, 8'd200}, {8'd50, 8'd20}, {8'd150, 8'd220});
        setup_t = 1; boot();
        keys[K_A] = 1; frames(1);         check("Circle: its first point", {pen, px, py}, {1'b1, 8'd60, 8'd76});
        frames(4);                        check("Circle: a quarter turn", {pen, px, py}, {1'b1, 8'd84, 8'd100});
        keys[K_Y] = 1; frames(1);         check("Rub takes over: the pen lifts", pen, 0);
        frames(1);                        check("Rub: its point", {pen, px, py}, {1'b1, 8'd220, 8'd150});
        frames(2);                        check("Rub: 2 px", {pen, px, py}, {1'b1, 8'd222, 8'd148});
        keys[K_A] = 0; keys[K_Y] = 0; frames(8); check("Rub ends", pen, 0);
        keys[K_X] = 1; frames(1);         check("Swipe Right: start", {pen, px, py}, {1'b1, 8'd20, 8'd50});
        keys[K_X] = 0; frames(6);         check("Swipe Right: 96 px", {pen, px, py}, {1'b1, 8'd116, 8'd50});
        frames(1);                        check("Swipe Right: ends", pen, 0);
        rot = 2'd2; keys[K_X] = 1; frames(2); check("Rotate CW: Right is DS Up", {pen, px, py}, {1'b1, 8'd20, 8'd34});
        keys[K_X] = 0; frames(8); rot = 2'd1; keys[K_X] = 1; frames(2);
        check("Rotate CCW: Right is DS Down", {pen, px, py}, {1'b1, 8'd20, 8'd66});
        keys[K_X] = 0; frames(8); rot = 2'd0;

        // ---- 7. nothing to ask for: no setup
        gest = 16'h0000; setup_again(); frames(3); check("all None: no setup", tp_setup, 0);

        // ---- 8. a ROM over 64 MiB: the block 64 MiB on is another block, not the last one again
        rom_read(32'h0010_0000); ax = cmds;
        rom_read(32'h0010_0010);          check("ROM: the same block needs no fetch", cmds, ax);
        rom_read(32'h0410_0000);          check("ROM: the block 64 MiB on is fetched", cmds > ax, 1);

        $display("the firmware's write: at most %0d clocks after the frame pulse (+slow=%0d)", late, slow);
        if (errors == 0) $display("WALK PASS"); else $display("WALK FAIL (%0d)", errors);
        $finish;
    end
endmodule
