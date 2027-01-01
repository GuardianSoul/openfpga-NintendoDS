// SPDX-License-Identifier: MIT
// Pocket controls of the DS core (plan.md, "Controls and screen layouts",
// the maintainer 2026-10-23), on clk_bus.
//
// openfpga-PlayStation's SELECT combos (rtl/pocket/psx_pocket_pad_combo.sv, its timers in DS frames,
// module psx_pocket_pad) with L, R, A and Y enabled: while SELECT is
// held, those keys are held back from the game and reported as combos (so the
// A press that toggles touch mode never reaches the game); a short
// SELECT tap still reaches the game as a pulse, and SELECT held alone passes
// through. The DS has its own L, R and SELECT, which reach the game outside
// combos.
// Core Settings (tools/ds/settings.py) choose:
//   Screen Toggle     (combo_sel[0] = its value != 0) 0: SELECT+L previous layout, SELECT+R next layout; 1: Off.
//                     (Its L3 option, a docked controller's left stick button, left the menu on 2026-12-01 and the
//                     logic on 2026-12-19: a saved 2 now acts as Off)
//   Touch Toggle      SELECT + A: touch mode; Off, A reaches the game with SELECT (all four face buttons did it until
//                     2026-12-28, the maintainer: the others are free for other uses. X and B are the game's)
//   Fast Forward      SELECT + Y switches it, or runs it while held; Off, Y reaches the game with SELECT
//   Touch: Mark Points  a check. The firmware (sw/scpu/cache.c) owns it: turned on it asks for each button in turn
//                     (turned off it forgets the points), records the points and keeps them on the SD card. Hardware only holds
//                     "setup runs" (setup): touch mode, the bottom screen alone, and the face buttons, the D-pad and
//                     START (no point for this button) kept from the game. A SELECT combo cancels it and does
//                     its normal thing
//   Touch: D-Pad Cursor  None (the D-pad reaches the game), Slow 1, Normal 3, Fast 6 px a frame
//   A/B/X/Y in Touch Mode  what each face button does in touch mode (gest)
// layout_set (a layout chosen from the menu, applied at once) has no menu
// entry since #217: core_top_ds ties it to none.
// Layouts: stacked -> top only -> bottom only -> stacked (SELECT+R; SELECT+L
// the other way round). SELECT + L + R goes to stacked, and from there back to the single screen shown last. With Screen Mode Picture
// in Picture (the maintainer 2026-12-21) SELECT+L and SELECT+R each swap the screens,
// SELECT + L + R hides or shows the small one and, while it shows, SELECT + the
// D-pad moves it that way and SELECT + START makes it a step more transparent, round again after 100%
// (0, 25, 50, 75, 100%). Screen Toggle Off turns these off too.
// With Screen Mode Focused Screen (one screen large, the other at its own size; the maintainer 2026-12-18, issue 20) SELECT+L and
// SELECT+R each swap the large screen (the maintainer 2026-12-19: presses alternate top, bottom, top), SELECT + L + R hides or shows
// the other one (the maintainer 2026-12-24; the large one is then alone, as Picture in Picture with its small screen hidden).
// All three act when the shoulders come up, so L then R is the pair, never a step.
// Touch mode (SELECT + A): the D-pad moves a
// cursor over the bottom screen (clamped to 256 x 192); each face button is,
// by its gest setting, a game button (Button: reaches the game), the pen at
// the cursor (Touch: down while held, A's default) or a gesture drawn from
// the cursor (2026-11-06, for TWEWY's psychs and Ranger's captures).
// The D-pad and the buttons that touch don't reach the game.
// Gestures: a press starts one at the next DS frame (none while another
// runs); the pen is down at one point per frame and goes up after the last
// (pen_x/pen_y, clamped to the screen; the cursor stays where it is):
//   Circle / Big Circle  radius 24 / 48 px, 16 points clockwise from the
//                        top, again while the button is held (Ranger's loops)
//   Swipe Up/Left/Down/Right  96 px from the cursor in 12 frames (13 points, 8 px
//                        apart; TWEWY's Pyrokinesis casts nothing from 48 px)
// Top only (2026-10-28): the normal controls. No touch, cursor or pen;
// SELECT + A is no combo there (the button reaches the game); only
// SELECT+L/R still change the layout. Touch mode's state is kept and applies
// again when a layout with the bottom screen returns.
// A docked analog controller (APF type 3 in cont1_key[31:28]; other types
// carry no stick values, so the sticks are ignored, the maintainer 2026-10-28):
//   left stick: the D-pad, OR'd with it (thresholds 0x40/0xC0, released at
//               0x58/0xA8: hysteresis)
//   right stick: moves the cursor without touch mode, (deflection - 32) / 8
//               pixels a frame (up to 11) beyond a dead zone of 32
//   R3 (the right stick pressed): the pen at the cursor
// The cursor shows (cursor) in touch mode or with an analog controller while
// it moved, the pen went down or touch mode was switched on in the last 180
// DS frames (3 s), never in top only.
// ds_keys is the pad as the game sees it, in APF bit order.
// FW = 1 (core_top_ds SHELL_CPU = 1, docs/space-ctl.md): the per-frame work (the left stick's D-pad, the cursor and
// its idle count, the gestures, the touch points and their setup) runs in SERV's firmware (sw/scpu/cache.c, ctl_step)
// after each frame pulse (DS line 0); hardware keeps the pad, the toggles and the live masks. Registers
// (nds_cart_scpu):
//   read 4  (io_sel 0; takes the frame) at the frame [7:0] keys[7:0] (the D-pad in DS axes, A, B, X, Y), [8] touch,
//           [9] analog && !top only; the sticks now (value / 8, and for the left stick whether value % 8 != 0):
//           [15:10] {LX / 8, LX % 8 != 0}, [21:16] the same for LY, [26:22] cursor stick X, [31:27] cursor stick Y
//   read 5  (io_sel 1) the settings: [15:0] gest, [17:16] dpad, [18] setup_t, [19] START, [21:20] rotation,
//           [22] setup runs
//   read 0  [21] a frame waits (io_pend), [20] the pen was down at that frame
//   write 1 the frame's results: [7:4] LY, [3:0] LX, each {this sample holds a press above, below, presses above,
//           below} (the left stick's D-pad, applied on every clock); [8] the pen is down, [9] the cursor is shown,
//           [12:10] its colour, [13] the help card is drawn, [14] start setup, [15] end it, [31:16] {y, x} the pen
// The pen (position and contact together) reaches the DS only at pen_take, a fixed DS line between the games'
// reads: Nintendo's library samples the panel at lines 0, 66, 131 and 197, and the firmware's write landed inside the
// first of them on every press, so a read could mix "no contact" (X reads 0) with contact.
`default_nettype none
module nds_controls #(
    parameter FW = 0
) (
    input wire clk, reset,
    input wire [15:0] apf_keys,             // cont1_key[15:0], any clock (synchronised inside)
    input wire [3:0] apf_type,              // cont1_key[31:28], any clock
    input wire [31:0] apf_joy,              // cont1_joy {RY, RX, LY, LX}, any clock
    input wire frame,                       // one pulse per DS frame
    input wire [1:0] combo_sel,             // off: [0] SELECT + L/R, [1] SELECT + A/B/X/Y
    input wire [15:0] gest,                 // {Y, X, B, A} in touch mode, 4 bits each: 0 Button, 1 Touch, 2 Circle,
                                            // 3 Big Circle, 4-7 Swipe Up, Left, Down, Right, 8 Rub (the maintainer
                                            // 2026-12-15: a small back-and-forth wiggle that repeats while held).
                                            // Touch Point is gone: a point is where a gesture starts from, and the
                                            // Mark Points mask says which buttons carry one
    input wire setup_t,                     // Touch: Mark Points, the menu's check (the firmware's): turned on it starts setup, off forgets the points
    output reg card = 0,                    // ... and its help card is drawn (nds_video card)
    output reg setup = 0,                   // setup runs: touch mode, the bottom screen only
    output reg [2:0] cur_col = 0,           // the cursor's colour (write 1 [12:10]; nds_video)
    input wire [1:0] dpad,                  // Touch: D-Pad Cursor: 0 None (the D-pad reaches the game), 1 slow,
                                            // 2 normal, 3 fast
    input wire [1:0] rotation,              // Screen Mode Rotate CW/CCW: 0 off, 1 left (CCW), 2 right (CW)
    input wire [1:0] layout_set,            // Screen Layout
    input wire set_new,                     // pulse: the settings above changed
    input wire pip_on,                      // Screen Mode Picture in Picture
    input wire focus_on,                    // Screen Mode Focused Screen: the Screen Toggle combo swaps the large screen instead of the layout
    output reg focus_bot = 0,               // ... or Picture in Picture: the bottom screen large
    output wire pip_show,                   // the small screen shows
    output reg [2:0] pip_pos = 1,           // its place, clockwise: 0 bottom right, 1 bottom (the start), 2 bottom left, 3 left, 4 top
                                            // left, 5 top, 6 top right, 7 right
    output reg [2:0] pip_alpha = 0,         // its transparency, in quarters (4, 100%: not drawn, its place kept)
    input wire [1:0] ff_sel,                // Fast Forward: 0 off, [0] SELECT + Y switches it on and off, [1] while it is held
    output reg ff = 0,                      // the player wants it (nds_ff)
    output reg [1:0] layout = 0,            // 0 stacked, 1 top only, 2 bottom only
    output wire touch,                      // touch mode, in effect (not in top only)
    output wire cursor,                     // draw the cursor
    output wire pen,
    output wire [7:0] cur_x, cur_y,         // the cursor (FW = 1: the pen's point)
    output wire [7:0] pen_x, pen_y,         // where the pen touches and the cursor is drawn: the cursor, or a gesture's point
    output reg blow = 0,                    // a Blow button is held: the DS's microphone hears blowing (nds_spi)
    output wire [15:0] ds_keys,
    // FW = 1: SERV's registers (nds_cart_scpu, clk)
    input wire pen_take,                    // one pulse per DS frame, clear of the games' touch reads: the pen changes here
    input wire io_we1,                      // write 1 (io_wd)
    input wire io_take,                     // read 4
    input wire io_sel,                      // 1: io_r0 is read 5's settings
    input wire [31:0] io_wd,
    output wire io_pend,                    // a frame waits for the firmware
    output wire [31:0] io_r0,               // reads 4 and 5
    output wire io_pen                      // read 0's bit 20
);
    // Picture in Picture: SELECT + the D-pad moves the small screen that way over the eight places round the large one, across its middle too,
    // and not past the edge (2026-12-24). Top left 4, top 5, top right 6, left 3, right 7, bottom left 2, bottom 1, bottom right 0
    function automatic [2:0] pip_move(input [2:0] p, input [3:0] d);        // d: right, left, down, up
        casez ({d, p})
            7'b???1_010: pip_move = 3'd3; 7'b???1_011: pip_move = 3'd4; 7'b???1_001: pip_move = 3'd5; 7'b???1_000: pip_move = 3'd7; 7'b???1_111: pip_move = 3'd6;
            7'b??10_100: pip_move = 3'd3; 7'b??10_011: pip_move = 3'd2; 7'b??10_101: pip_move = 3'd1; 7'b??10_110: pip_move = 3'd7; 7'b??10_111: pip_move = 3'd0;
            7'b?100_110: pip_move = 3'd5; 7'b?100_101: pip_move = 3'd4; 7'b?100_111: pip_move = 3'd3; 7'b?100_000: pip_move = 3'd1; 7'b?100_001: pip_move = 3'd2;
            7'b1000_100: pip_move = 3'd5; 7'b1000_101: pip_move = 3'd6; 7'b1000_011: pip_move = 3'd7; 7'b1000_010: pip_move = 3'd1; 7'b1000_001: pip_move = 3'd0;
            default: pip_move = p;
        endcase
    endfunction
    localparam UP = 0, DOWN = 1, LEFT = 2, RIGHT = 3, R3 = 13, START = 15;
    reg pip_hid = 0;                        // the small screen is hidden (its place stays); Picture in Picture and Focused Screen
    wire two_on = pip_on || focus_on;
    assign pip_show = !pip_hid;
    // no touch while the bottom screen isn't shown: top only, or PiP or Focused with the top screen main and the small one hidden
    wire top_only = !setup && (two_on ? !focus_bot && pip_hid : layout == 2'd1);
    wire [15:0] buttons;
    wire [5:0] combos;
    wire [3:0] docked, dpc;                 // dpc: SELECT + the D-pad (Picture in Picture)
    wire stc, yc;                           // SELECT + START, there too; SELECT + Y
    psx_pocket_pad pad (.clk1x(clk), .reset_n(!reset), .apf_keys(apf_keys), .tick(frame),
        .combo_enable({2'b00, !combo_sel[1], 1'b0, {2{!combo_sel[0]}}}),
        .dpad_combo_enable(pip_on && !pip_hid && !combo_sel[0]), .y_combo_enable(|ff_sel), .dpad_pass(!touch || dpad == 2'd0), .buttons(buttons), .combos(combos), .dpad_combos(dpc), .start_combo(stc), .y_combo(yc), .docked(docked));
    reg dpc_q = 0;                          // one step a press
    wire dp_go = |dpc && !dpc_q;
    // SELECT + START acts when START comes up (a soft reset's START reaches the game instead: buttons[START])
    reg stc_q = 0;
    wire st_go = stc_q && !stc && !buttons[START];
    // Fast Forward (2026-12-27; on SELECT + Y since 2026-12-28, his idea: no other shortcut has it), or a docked controller's
    // R2: a press switches it, or it runs while Y (SELECT may come up) or R2 is held
    reg ffk_q = 0;
    wire ffk = yc || docked[1];
    always @(posedge clk) begin
        ffk_q <= ffk;
`ifdef CTL_FF_MUT
        ff <= !reset && (ff_sel[1] ? ffk : ff ^ (ffk && !ffk_q));   // (mutant: the switch works while it is Off)
`else
        ff <= !reset && (ff_sel[1] ? ffk : ff_sel[0] && ff ^ (ffk && !ffk_q));
`endif
    end
    // combos: [0] SELECT + L, [1] SELECT + R, [2] Y, [3] A, [4] X, [5] B
    wire c_touch = combos[3];
    // the shoulders with SELECT: sh collects which were down; what they mean is known when both are up. START with
    // SELECT ends the combos (the pad passes everything to the game: L + R + START + SELECT is the games' soft reset), so
    // what was collected is dropped without acting
    wire sh_held = combos[0] | combos[1];
    wire sh_go = !sh_held && !buttons[START];
    reg [1:0] sh = 0;                       // {R, L}
    always @(posedge clk) sh <= reset || !sh_held ? 2'd0 : sh | combos[1:0];
    wire act_p = sh_go && sh == 2'b01;
    wire act_n = sh_go && sh == 2'b10;
    wire act_r = sh_go && sh == 2'b11;      // SELECT + L + R
    // the analog controller: its type, and the sticks sampled once a DS frame (they move at most once a millisecond,
    // so a sample caught mid-update is one frame's cursor step at worst; the D-pad's stick up to a frame later).
    // Only each axis's top five bits ({RY, RX, LY, LX}[7:3]) are kept, and for the left stick whether its low three
    // are nonzero: the D-pad thresholds (exact) and the cursor rate need no more (area, 2026-10-28)
    (* async_reg = "true" *) reg ana1 = 0, ana = 0;
    always @(posedge clk) begin ana1 <= apf_type == 4'h3; ana <= ana1; end
    reg [3:0] sdir = 0;                     // the left stick as the D-pad (up, down, left, right)
    wire [15:0] keys = buttons | {12'd0, sdir};
    // Undo the scaler's rotation for cursor movement. Positions and gestures
    // are in DS coordinates. Inverting a quantized stick sample negates its rate.
    // (setup shows the bottom screen upright)
    wire rotate_left = rotation == 2'd1 && !setup, rotate_right = rotation == 2'd2 && !setup;
    wire [3:0] cursor_dirs = rotate_left  ? {keys[UP], keys[DOWN], keys[RIGHT], keys[LEFT]} :
                             rotate_right ? {keys[DOWN], keys[UP], keys[LEFT], keys[RIGHT]} : keys[3:0];
    wire [4:0] rx_in = apf_joy[23:19], ry_in = apf_joy[31:27];
    wire [9:0] cursor_stick = rotate_left  ? {rx_in, ~ry_in} :
                              rotate_right ? {~rx_in, ry_in} : {ry_in, rx_in};
    wire pen_ana = ana && !top_only && !setup && buttons[R3];
    reg touch_on = 0;                       // touch mode as toggled (kept through top only)
    // The Touch Toggle while the bottom screen isn't shown brings it up (the stacked screens, or PiP's small screen) with
    // touch mode on; turning touch mode off puts the view back, unless it was changed meanwhile (2026-12-17)
    reg back_top = 0, back_hid = 0;         // ... back to top only, to the small screen hidden
    assign touch = touch_on && !top_only;
    reg c_touch_q = 0;
    wire touch_tgl = c_touch && !c_touch_q;
    reg [1:0] layout_q = 0;                 // the menu's layout last applied
    // SELECT + L + R: to the stacked screens, and from them back to the one screen shown last (2026-12-28), the top one at first
    reg one_bot = 0;
    always @(posedge clk) if (reset) one_bot <= 0; else if (layout != 2'd0) one_bot <= layout[1];
    wire set_start = io_we1 && io_wd[14];   // the firmware starts setup
    wire touch_up = (touch_tgl || set_start) && !touch_on;   // touch mode switched on (FW = 0: the cursor's idle count resets)
    always @(posedge clk) begin
        c_touch_q <= c_touch; dpc_q <= |dpc; stc_q <= stc;
        if (reset) begin
            layout <= 0; layout_q <= 0; touch_on <= 0; setup <= 0; pip_hid <= 0; pip_pos <= 3'd1; pip_alpha <= 0; back_top <= 0; back_hid <= 0;
            focus_bot <= 0;
        end else begin
            if (set_new) layout_q <= layout_set;
            if (set_new && layout_set != layout_q) layout <= layout_set == 2'd3 ? 2'd0 : layout_set;
            else if (two_on) begin              // (dp_go, st_go: Picture in Picture only, dpad_combo_enable)
                if (act_r) pip_hid <= !pip_hid;
                else if (act_n || act_p) focus_bot <= !focus_bot;
                if (dp_go) pip_pos <= pip_move(pip_pos, dpc);
                if (st_go) pip_alpha <= pip_alpha[2] ? 3'd0 : pip_alpha + 1'b1;
            end
            else if (act_r) layout <= layout != 2'd0 || setup ? 2'd0 : one_bot ? 2'd2 : 2'd1;
            else if (act_n) layout <= layout == 2'd2 ? 2'd0 : layout + 1'b1;
            else if (act_p) layout <= layout == 2'd0 ? 2'd2 : layout - 1'b1;
            if (act_n || act_p || act_r || dp_go || st_go || set_new && layout_set != layout_q) begin back_top <= 0; back_hid <= 0; end
            if (set_start) begin setup <= 1; touch_on <= 1; end
            else if (touch_tgl) begin
                touch_on <= !touch_on || top_only; setup <= 0;
                if (top_only) begin
                    if (two_on) pip_hid <= 0; else layout <= 2'd0;
                    back_hid <= two_on; back_top <= !two_on;
                end else if (touch_on) begin
                    if (back_top) layout <= 2'd1;
                    if (back_hid) pip_hid <= 1;
                    back_top <= 0; back_hid <= 0;
                end
            end
            else if (io_we1 && io_wd[15] || act_n || act_p || act_r) setup <= 0;   // (touch mode stays on)
        end
    end
    // gestures: the face buttons as the frame before (a press is a new one), the gesture running, its kind and
    // button and its point (step)
    wire [3:0] fb = keys[7:4];              // A, B, X, Y
    reg g_act = 0;
    wire [3:0] g_blow;                      // is Blow (9, the one code with bits 3 and 0; no pen, no point, no gesture)
    always @(posedge clk) blow <= !reset && touch && !setup && |(fb & g_blow);
    wire [3:0] g_on, g_pen, g_gest;         // the button doesn't reach the game; is the pen; draws a gesture
    genvar gi;
    generate
        for (gi = 0; gi < 4; gi = gi + 1) begin : gb
            assign g_on[gi] = gest[4 * gi +: 4] != 4'd0 || setup;   // (setup: the press that records a point only does that)
            assign g_pen[gi] = gest[4 * gi +: 4] == 4'd1;
            assign g_blow[gi] = gest[4 * gi + 3] && gest[4 * gi];
            assign g_gest[gi] = gest[4 * gi +: 4] != 4'd0 && gest[4 * gi +: 4] != 4'd1 && !g_blow[gi];   // 2..8 draw; 0 None, 1 Touch, 9 Blow do not
        end
    endgenerate
    wire shown;                             // the cursor was used in the last 180 DS frames
    // the right stick: pixels a frame beyond the dead zone of 32, (deflection - 32) / 8 in steps of 8
    function automatic [3:0] rate(input [4:0] v);
        reg [3:0] m;
        m = v[4] ? v[3:0] : ~v[3:0];        // deflection / 8 (one's complement below the centre)
        rate = m > 4'd4 ? m - 4'd4 : 4'd0;
    endfunction
    // the point's offset from the cursor, a sixteenth of a turn apart, for x at the step and for y (-cos) a
    // quarter turn further on: Circle 2 round(12 sin), Big Circle round(48 sin) (the maintainer: Circle the 24 px Big
    // Circle was, Big Circle twice that, a loop in 16 frames for both: 32 points was too slow; about 19 px a
    // frame, and Ranger still captures); a swipe's 8 px a step
    function automatic signed [4:0] sin12(input [3:0] k);
        reg [4:0] m;
        case (k[2:0])
            3'd0: m = 5'd0; 3'd1: m = 5'd5; 3'd2: m = 5'd8; 3'd3: m = 5'd11;
            3'd4: m = 5'd12; 3'd5: m = 5'd11; 3'd6: m = 5'd8; default: m = 5'd5;
        endcase
        sin12 = k[3] ? -m : m;
    endfunction
    function automatic signed [6:0] sin48(input [3:0] k);
        reg [6:0] m;
        case (k[2:0])
            3'd0: m = 7'd0; 3'd1: m = 7'd18; 3'd2: m = 7'd34; 3'd3: m = 7'd44;
            3'd4: m = 7'd48; 3'd5: m = 7'd44; 3'd6: m = 7'd34; default: m = 7'd18;
        endcase
        sin48 = k[3] ? -m : m;
    endfunction
    generate if (FW == 0) begin : g_hw
    // Screen Rotation: a swipe goes the way it reads on the turned screen: its direction (k Up 0, Left 1, Down 2,
    // Right 3) a quarter turn on. Circles and Rub need nothing. (FW = 1: the firmware turns them)
    wire [15:0] gest_r;
    for (gi = 0; gi < 4; gi = gi + 1) begin : gr
        wire [3:0] k = gest[4 * gi +: 4];
        assign gest_r[4 * gi +: 4] = {k[3:2], k[2] ? k[1:0] + (rotate_right ? 2'd1 : rotate_left ? 2'd3 : 2'd0) : k[1:0]};
    end
    reg [7:0] c_xq = 8'd128, c_yq = 8'd96;  // the cursor
    assign cur_x = c_xq; assign cur_y = c_yq;
    // the point through a register: pen_x/pen_y reach the DS on clk_sys, so the adds stay off that crossing; the pen
    // goes down with it, a clock after the gesture starts (g_vis)
    reg [7:0] g_x = 0, g_y = 0;
    reg g_vis = 0;
    always @(posedge clk) g_vis <= g_act && touch;
    assign pen_x = g_vis ? g_x : cur_x;
    assign pen_y = g_vis ? g_y : cur_y;
    assign pen = touch && (g_vis || |(fb & g_pen)) || pen_ana;
    reg [21:0] joy = {2'b00, {4{5'h10}}};
    always @(posedge clk)
        if (frame) joy <= {|apf_joy[10:8], |apf_joy[2:0], cursor_stick, apf_joy[15:11], apf_joy[7:3]};
    wire [4:0] lx = joy[4:0], ly = joy[9:5], rx = joy[14:10], ry = joy[19:15];   // value / 8
    wire lx_f = joy[20], ly_f = joy[21];                                            // value % 8 != 0
    // pressed below 0x40 / above 0xC0, released from 0x58 / at 0xA8 and below (v > 8k: v/8 > k, or v/8 = k
    // with low bits)
    always @(posedge clk)
        if (reset || !ana) sdir <= 0;
        else begin
            sdir[UP]    <= sdir[UP]    ? ly < 5'd11 : ly < 5'd8;
            sdir[DOWN]  <= sdir[DOWN]  ? ly > 5'd21 || ly == 5'd21 && ly_f : ly > 5'd24 || ly == 5'd24 && ly_f;
            sdir[LEFT]  <= sdir[LEFT]  ? lx < 5'd11 : lx < 5'd8;
            sdir[RIGHT] <= sdir[RIGHT] ? lx > 5'd21 || lx == 5'd21 && lx_f : lx > 5'd24 || lx == 5'd24 && lx_f;
        end
    wire [3:0] rsx = rate(rx), rsy = rate(ry);
    wire stick_move = ana && !top_only && (rsx != 0 || rsy != 0);
    wire [7:0] step = dpad == 2'd0 ? 8'd0 : dpad == 2'd1 ? 8'd1 : dpad == 2'd3 ? 8'd6 : 8'd3;   // None: no step
    reg [7:0] idle = 8'd180;                // DS frames since the cursor was last used (180: hidden)
    wire moving = touch && |keys[3:0];
    // the cursor's step a frame and its direction: the D-pad's (touch mode) or the right stick's; one add and
    // clamp per axis serves both (they never move it in the same frame), a zero step leaves it
    wire [7:0] sy = touch ? (cursor_dirs[UP] || cursor_dirs[DOWN] ? step : 8'd0) : {4'd0, rsy};
    wire [7:0] sx = touch ? (cursor_dirs[LEFT] || cursor_dirs[RIGHT] ? step : 8'd0) : {4'd0, rsx};
    wire sy_neg = touch ? cursor_dirs[UP] : !ry[4];
    wire sx_neg = touch ? cursor_dirs[LEFT] : !rx[4];
    wire mv = !reset && frame && (touch || stick_move);    // the cursor moves (by q_x/q_y, below)
    wire [7:0] q_x, q_y;
    always @(posedge clk)
        if (reset) begin
            c_xq <= 8'd128; c_yq <= 8'd96; idle <= 8'd180;
        end else begin
            if (touch_up) idle <= 0;
            else if (frame) idle <= moving || stick_move || pen ? 8'd0 : idle == 8'd180 ? idle : idle + 1'b1;
            if (mv) begin c_xq <= q_x; c_yq <= q_y; end
        end
    assign shown = idle != 8'd180;
    reg [3:0] fb_q = 0;
    reg [3:0] g_kind = 0;                  // the gesture's code, 0..8 (Rub is 8: a wiggle, not a direction)
    reg [1:0] g_btn = 0;
    reg [3:0] g_step = 0;
    wire [3:0] g_new = fb & ~fb_q & g_gest;
    wire [1:0] g_sel = g_new[0] ? 2'd0 : g_new[1] ? 2'd1 : g_new[2] ? 2'd2 : 2'd3;
    wire g_circle = !g_kind[2];
    wire g_big = g_circle && g_kind[0];
    wire g_rub = g_kind == 4'd8;                          // a wiggle that repeats while held, as a circle does
    wire g_end = g_step == (g_rub ? 4'd7 : g_circle ? 4'd15 : 4'd12);   // the last point
    always @(posedge clk)
        if (reset || !touch) begin
            g_act <= 0; fb_q <= 4'hF;       // (a button held as touch mode starts draws nothing)
        end else if (frame) begin
            fb_q <= fb;
            if (g_act) begin
                g_step <= g_end ? 4'd0 : g_step + 1'b1;    // (a circle's repeat starts at its first point)
                if (g_end) g_act <= (g_circle || g_rub) && fb[g_btn];
            end
            /* a new press takes the gesture over (on hardware with NDSPlay058sm4: "gestures don't seem to
             * cancel each other ... a big circle does not interrupt the old on on press"). A circle repeats while
             * its button is held, so g_act stayed 1 and the |g_new branch was never reached: the second gesture
             * waited for the first to end. Both now — the hardware's own g_new and the firmware's io_wd bit 8 */
            if (|g_new) begin
                g_act <= 1; g_kind <= gest_r[4 * g_sel +: 4]; g_btn <= g_sel; g_step <= 0;
            end
        end
    wire signed [5:0] s_x = {sin12(g_step), 1'b0}, s_y = {sin12(g_step + 4'd4), 1'b0};
    wire signed [7:0] c_x = g_big ? sin48(g_step) : s_x;
    wire signed [7:0] c_y = g_big ? sin48(g_step + 4'd4) : s_y;
    wire [7:0] sw = {1'b0, g_step[3:0], 3'b000};            // step * 8 (up to 96)
    wire signed [7:0] sw_s = g_kind[1] ? sw : -sw;           // Down/Right +, Up/Left -
    // Rub (the maintainer 2026-12-15): 2 px each way over 8 points, x and y out of phase so it scrubs rather than slides.
    // The first cut was 3 px over 4 points, which "is way too fast ... it looks like it teleports". The magnitude counts 0 1 2 1 over the low two bits and g_step[2] is the sign, so the eight points are
    // 0 +1 +2 +1 0 -1 -2 -1: a triangle interpolated like a swipe's travel, not a square wave (on hardware
    // with NDSPlay058sm6: "rub speed is decent but seems like its not interpolating its location like a swipe does")
    wire [1:0] rb_l = g_step[1:0];
    wire [2:0] rb_t = rb_l == 2'd3 ? 3'd1 : {1'b0, rb_l};
    wire signed [7:0] rb_x = g_step[2] ? -$signed({5'd0, rb_t}) : $signed({5'd0, rb_t});
    wire signed [7:0] rb_y = -rb_x;
    wire signed [7:0] dx = g_rub ? rb_x : g_circle ? c_x : g_kind[0] ? sw_s : 8'sd0;
    wire signed [7:0] dy = g_rub ? rb_y : g_circle ? -c_y : g_kind[0] ? 8'sd0 : sw_s;
    // one add and clamp to the screen per axis (area, 2026-11-06): the cursor's step on the frame it moves, the
    // gesture's point on every other clock. g_x/g_y skip the frame clock, when they would load what they hold
    // (the cursor and the step change only on frame clocks, and two never follow each other: frame is one
    // pulse per DS frame)
    wire signed [7:0] ox = mv ? (sx_neg ? -$signed(sx) : $signed(sx)) : dx;
    wire signed [7:0] oy = mv ? (sy_neg ? -$signed(sy) : $signed(sy)) : dy;
    wire signed [9:0] px = $signed({2'b00, cur_x}) + ox, py = $signed({2'b00, cur_y}) + oy;
    assign q_x = px[9] ? 8'd0 : px[8] ? 8'd255 : px[7:0];
    assign q_y = py[9] ? 8'd0 : py > 10'sd191 ? 8'd191 : py[7:0];
    always @(posedge clk) if (!mv) begin g_x <= q_x; g_y <= q_y; end
    assign io_pend = 1'b0;
    assign io_r0 = 32'd0;
    assign io_pen = 1'b0;
    end else begin : g_fw
    // the frame's inputs, latched at its pulse (the firmware reads them later)
    reg pend = 0, shown_q = 0, pen_q = 0;
    reg [10:0] snap = 0;
    reg [2:0] g_col = 0;                    // the firmware's colour, taken with its point: setup's cross is another one each frame
    reg [3:0] s_press = 0, s_hold = 0;
    reg [15:0] g_yx = {8'd96, 8'd128}, pen_yx = {8'd96, 8'd128};   // the firmware's point; the DS's
    always @(posedge clk) begin
        if (frame) snap <= {pen, ana && !top_only, touch, fb, cursor_dirs};
        if (frame) pend <= 1; else if (io_take) pend <= 0;
        // the firmware's results. The left stick's D-pad: for each direction whether this frame's sample presses it
        // and whether it holds a press, applied on every clock as above
        if (io_we1) begin
            s_press <= {io_wd[1:0], io_wd[5:4]}; s_hold <= {io_wd[3:2], io_wd[7:6]};
            g_act <= io_wd[8]; card <= io_wd[13]; shown_q <= io_wd[9]; g_col <= io_wd[12:10]; g_yx <= io_wd[31:16];
        end
        sdir <= reset || !ana ? 4'd0 : sdir & s_hold | ~sdir & s_press;
        if (pen_take) begin pen_yx <= g_yx; cur_col <= g_col; pen_q <= g_act && touch || pen_ana; end
        if (reset) begin pend <= 0; shown_q <= 0; s_press <= 0; s_hold <= 0; g_act <= 0; pen_q <= 0; end
    end
    assign shown = shown_q;
    assign pen = pen_q;
    assign {pen_y, pen_x} = pen_yx;
    assign cur_x = pen_x; assign cur_y = pen_y;
    assign io_pend = pend;
    assign io_r0 = io_sel ? {9'd0, setup, rotation, keys[START], setup_t, dpad, gest} :
                   {cursor_stick, apf_joy[15:11], |apf_joy[10:8], apf_joy[7:3], |apf_joy[2:0], snap[9:0]};
    assign io_pen = snap[10];
    end endgenerate
    assign cursor = !top_only && (touch || ana) && (shown || blow);      // (Blow shows it, as a microphone)
    // in touch mode the buttons that touch and the D-pad (it drives the cursor) are held back from the game; with
    // Touch: D-Pad Cursor None the D-pad is the game's, except in setup, which needs it
    assign ds_keys = touch ? keys & ~{setup, 7'd0, g_on, dpad == 2'd0 && !setup ? 4'h0 : 4'hF} : keys;
endmodule
`default_nettype wire
