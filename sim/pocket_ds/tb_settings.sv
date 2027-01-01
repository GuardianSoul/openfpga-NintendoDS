// Core Settings and controls (tools/ds/settings.py, nds_controls.sv,
// core_top_ds.sv's settings crossing, copied here): bridge writes on
// clk_74a reach the controls on clk_bus as one packet and change what the
// SELECT combos and the cursor speed do (A is the pen; SELECT+R or L the
// layout). Run by sim/pocket_ds/settings_test.py (also with planted bugs).
`timescale 1ns/1ps
module tb_settings;
    `include "nds_settings.svh"
    reg clk_74a = 0, clk = 0, reset = 1;
    always #6.7 clk_74a = !clk_74a;
    always #14.9 clk = !clk;
    reg bridge_wr = 0;
    reg [31:0] bridge_addr = 0, bridge_wr_data = 0;
    reg [15:0] keys = 0;
    reg [3:0] ctype = 4'h1;                 // the APF controller type (1: the Pocket's own buttons)
    reg [31:0] joy = 32'h8080_8080;         // {RY, RX, LY, LX}
    reg frame = 0;
    integer errors = 0;

    // ---- the settings crossing, as in core_top_ds.sv
    reg [SET_BITS-1:0] set_a = SET_DEFAULT;
    // a setting's value (a small option number) from either end of the bridge
    // word: with bridge_endian_little the APF delivers it byte-swapped, in
    // bits 31:24 (#253: the settings never changed on hardware); the other
    // byte is zero either way
    function automatic [3:0] set_v(input integer w);
        set_v = (bridge_wr_data[3:0] | bridge_wr_data[27:24]) & ((4'd1 << w) - 4'd1);
    endfunction
    always @(posedge clk_74a)
        if (bridge_wr && bridge_addr[31:8] == 24'h500000)
            case (bridge_addr[7:2])
                SET_SELECT_LR_IDX:     set_a[SET_SELECT_LR_BIT +: SET_SELECT_LR_W] <= set_v(SET_SELECT_LR_W);
                SET_SELECT_ABXY_IDX:   set_a[SET_SELECT_ABXY_BIT +: SET_SELECT_ABXY_W] <= set_v(SET_SELECT_ABXY_W);
                SET_DPAD_CURSOR_IDX:   set_a[SET_DPAD_CURSOR_BIT +: SET_DPAD_CURSOR_W] <= set_v(SET_DPAD_CURSOR_W);
                SET_SCREEN_MODE_IDX:   set_a[SET_SCREEN_MODE_BIT +: SET_SCREEN_MODE_W] <= set_v(SET_SCREEN_MODE_W);
                SET_ASPECT_RATIO_IDX:  set_a[SET_ASPECT_RATIO_BIT +: SET_ASPECT_RATIO_W] <= set_v(SET_ASPECT_RATIO_W);
                SET_SETUP_POINTS_IDX:  set_a[SET_SETUP_POINTS_BIT +: SET_SETUP_POINTS_W] <= set_v(SET_SETUP_POINTS_W);
                SET_CLOSE_LID_IDX:  set_a[SET_CLOSE_LID_BIT +: SET_CLOSE_LID_W] <= set_v(SET_CLOSE_LID_W);
                SET_A_IN_TOUCH_MODE_IDX: set_a[SET_A_IN_TOUCH_MODE_BIT +: SET_A_IN_TOUCH_MODE_W] <= set_v(SET_A_IN_TOUCH_MODE_W);
                SET_B_IN_TOUCH_MODE_IDX: set_a[SET_B_IN_TOUCH_MODE_BIT +: SET_B_IN_TOUCH_MODE_W] <= set_v(SET_B_IN_TOUCH_MODE_W);
                SET_X_IN_TOUCH_MODE_IDX: set_a[SET_X_IN_TOUCH_MODE_BIT +: SET_X_IN_TOUCH_MODE_W] <= set_v(SET_X_IN_TOUCH_MODE_W);
                SET_Y_IN_TOUCH_MODE_IDX: set_a[SET_Y_IN_TOUCH_MODE_BIT +: SET_Y_IN_TOUCH_MODE_W] <= set_v(SET_Y_IN_TOUCH_MODE_W);
                default: ;
            endcase
    wire [SET_BITS-1:0] set_b;
`ifdef TB_SET_RAW
    // core_top_ds SET_RAW: the buttons' touch settings, the D-pad cursor's and Mark Points' without the synchronizer
    localparam [SET_BITS-1:0] SET_NOSYNC = (SET_BITS'(15) << SET_A_IN_TOUCH_MODE_BIT) | (SET_BITS'(15) << SET_B_IN_TOUCH_MODE_BIT) |
        (SET_BITS'(15) << SET_X_IN_TOUCH_MODE_BIT) | (SET_BITS'(15) << SET_Y_IN_TOUCH_MODE_BIT) |
        (SET_BITS'((1 << SET_DPAD_CURSOR_W) - 1) << SET_DPAD_CURSOR_BIT) | (SET_BITS'(1) << SET_SETUP_POINTS_BIT);
    wire [SET_BITS-1:0] set_s;
    nds_sync #(.W(SET_BITS)) set_sync (.clk, .d(set_a), .q(set_s));
`ifdef SET_RAW_MUT
    assign set_b = (set_s & ~SET_NOSYNC) | (~set_a & SET_NOSYNC);
`else
    assign set_b = (set_s & ~SET_NOSYNC) | (set_a & SET_NOSYNC);
`endif
`else
    nds_sync #(.W(SET_BITS)) set_sync (.clk, .d(set_a), .q(set_b));
`endif
    // Screen Mode's derived settings, as core_top_ds.sv decodes them
    wire [2:0] screen_mode = set_b[SET_SCREEN_MODE_BIT +: SET_SCREEN_MODE_W];
    wire [1:0] screen_rotation = screen_mode == 3'd4 ? 2'd2 : screen_mode == 3'd5 ? 2'd1 : 2'd0;
    wire pip_on = screen_mode == 3'd2 || screen_mode == 3'd3;   // Screen Mode beats Fill (the maintainer 2026-12-15)
    wire video_fill = set_b[SET_ASPECT_RATIO_BIT] && !pip_on;    // ... and nds_video's fill is then ignored
    wire focus_on = screen_mode == 3'd6;
    wire pip_show, focus_bot;
    wire [2:0] pip_pos;
    wire [2:0] pip_alpha;

    wire [1:0] layout;
    wire touch, cursor, pen, blow;
    wire [7:0] cx, cy, px, py;
    wire [15:0] ds_keys;
    wire tp_setup;                                   // Touch: Mark Points running (the menu action)
    reg ctl_we1 = 0;                                 // the firmware's write 1: bit 14 starts setup, 15 ends it
    reg [31:0] ctl_wd = 0;
    nds_controls dut (.clk, .reset, .apf_keys(keys), .apf_type(ctype), .apf_joy(joy), .frame,
        .combo_sel({set_b[SET_SELECT_ABXY_BIT], set_b[SET_SELECT_LR_BIT +: 2] != 2'd0}), .gest({set_b[SET_Y_IN_TOUCH_MODE_BIT +: 4], set_b[SET_X_IN_TOUCH_MODE_BIT +: 4],
               set_b[SET_B_IN_TOUCH_MODE_BIT +: 4], set_b[SET_A_IN_TOUCH_MODE_BIT +: 4]}),
        .dpad(set_b[SET_DPAD_CURSOR_BIT +: 2]), .rotation(screen_rotation),
        .layout_set(2'd0), .set_new(1'b0),
        .layout, .touch, .cursor, .pen, .cur_x(cx), .cur_y(cy), .pen_x(px), .pen_y(py), .ds_keys, .blow(blow),
        .setup_t(set_b[SET_SETUP_POINTS_BIT]), .setup(tp_setup),
        .io_we1(ctl_we1), .io_wd(ctl_wd),
        .pip_on(pip_on), .focus_on(focus_on), .focus_bot(focus_bot), .pip_show(pip_show), .pip_pos(pip_pos), .pip_alpha(pip_alpha));
    // the same settings into FW = 1 (the shipped core): its settings word (read 5) and its setup
    wire [31:0] fw_set;
    wire [15:0] fw_keys;
    nds_controls #(.FW(1)) dut_fw (.clk, .reset, .apf_keys(keys), .apf_type(ctype), .apf_joy(joy), .frame,
        .combo_sel({set_b[SET_SELECT_ABXY_BIT], set_b[SET_SELECT_LR_BIT +: 2] != 2'd0}), .gest({set_b[SET_Y_IN_TOUCH_MODE_BIT +: 4], set_b[SET_X_IN_TOUCH_MODE_BIT +: 4],
               set_b[SET_B_IN_TOUCH_MODE_BIT +: 4], set_b[SET_A_IN_TOUCH_MODE_BIT +: 4]}),
        .dpad(set_b[SET_DPAD_CURSOR_BIT +: 2]), .rotation(screen_rotation),
        .layout_set(2'd0), .set_new(1'b0),
        .layout(), .touch(), .cursor(), .pen(), .cur_x(), .cur_y(), .pen_x(), .pen_y(), .ds_keys(fw_keys),
        .setup_t(set_b[SET_SETUP_POINTS_BIT]),
        .pip_on(pip_on), .focus_on(focus_on), .focus_bot(), .pip_show(), .pip_pos(), .pip_alpha(),
        .pen_take(1'b0), .io_we1(ctl_we1), .io_take(1'b0), .io_sel(1'b1), .io_wd(ctl_wd), .io_pend(), .io_r0(fw_set), .io_pen());
    // the firmware's write 1 into another FW = 1 instance: the pen's point and contact (walk_test.py runs the firmware)
    reg [31:0] pt_wd = 0;
    reg pt_we1 = 0, pt_take = 0;
    wire [7:0] fpx, fpy;
    wire fpen;
    nds_controls #(.FW(1)) dut_pt (.clk, .reset, .apf_keys(keys), .apf_type(ctype), .apf_joy(joy), .frame,
        .combo_sel(2'b00), .gest(16'd0), .dpad(2'd2), .rotation(2'd0),
        .layout_set(2'd0), .set_new(1'b0),
        .layout(), .touch(fpt), .cursor(), .pen(fpen), .cur_x(fcx), .cur_y(fcy), .pen_x(fpx), .pen_y(fpy), .ds_keys(),
        .setup_t(1'b0),
        .pip_on(1'b0), .focus_on(1'b0), .focus_bot(), .pip_show(), .pip_pos(), .pip_alpha(),
        .pen_take(pt_take), .io_we1(pt_we1), .io_take(1'b0), .io_sel(1'b0), .io_wd(pt_wd), .io_pend(), .io_r0(), .io_pen());
    wire fpt;
    wire [7:0] fcx, fcy;

    localparam K_DOWN = 1, K_UP = 0, K_LEFT_ = 2, K_RIGHT = 3, K_A = 4, K_B = 5, K_X = 6, K_Y = 7, K_L = 8, K_R = 9, K_SEL = 14, K_START = 15;
    task automatic wait_clk(input integer n); repeat (n) @(posedge clk); endtask
    task automatic setting(input integer idx, input integer v);
        @(posedge clk_74a) begin bridge_wr <= 1; bridge_addr <= 32'h5000_0000 | (idx << 2); bridge_wr_data <= {v[7:0], 24'd0}; end   // byte-swapped, as the APF delivers it (bridge_endian_little)
        @(posedge clk_74a) bridge_wr <= 0;
        wait_clk(40);
    endtask
    task automatic fw(input integer b);              // the firmware's write 1 with bit b
        @(posedge clk) begin ctl_we1 <= 1; ctl_wd <= 32'd1 << b; end
        @(posedge clk) ctl_we1 <= 0;
        wait_clk(4);
    endtask
    task automatic press(input integer k); keys[k] = 1; wait_clk(8); endtask
    task automatic release_(input integer k); keys[k] = 0; wait_clk(8); endtask
    task automatic combo(input integer k);
        // a shoulder's step waits for the shoulders to come up (nds_controls step_n/step_p, sh_up), so the
        // release inside press/release_ is what acts; no frame pulse is involved
        press(K_SEL); press(k); release_(k); release_(K_SEL);
        wait_clk(8);
    endtask
    // SELECT + L + R (2026-12-15): all three down together, so no shoulder steps on the way in
    task automatic combo3();
        keys[K_SEL] = 1; keys[K_L] = 1; keys[K_R] = 1; wait_clk(8);
        keys[K_L] = 0; keys[K_R] = 0; keys[K_SEL] = 0; wait_clk(8);
    endtask
    task automatic frames(input integer n);
        repeat (n) begin @(posedge clk) frame <= 1; @(posedge clk) frame <= 0; end
    endtask
    task automatic check(input string what, input integer got, input integer want);
        if (got !== want) begin $display("ERROR %s: %0d, expected %0d", what, got, want); errors++; end
    endtask

    initial begin
        wait_clk(10); reset = 0; wait_clk(40);
        check("default layout", layout, 0);
        // SELECT Combos default: SELECT+R next layout, SELECT+L previous, SELECT + A touch mode (2026-12-28; all four face buttons before)
        combo(K_R);                    check("SELECT+R next layout", layout, 1);
        combo(K_R); combo(K_R);        check("layout wraps forward", layout, 0);
        combo(K_L);                    check("SELECT+L previous layout (wraps back)", layout, 2);
        combo(K_L);                    check("SELECT+L previous layout", layout, 1);
        combo(K_L);                    check("SELECT+L back to stacked", layout, 0);
        // the toggling press is held back from the game while SELECT is down
        press(K_SEL); press(K_A);      check("SELECT+A: A held back", ds_keys[K_A], 0);
        release_(K_A); release_(K_SEL); wait_clk(8);
        check("SELECT+A touch mode", touch, 1);
        press(K_SEL); press(K_X); press(K_B); press(K_Y); check("SELECT + B, X, Y are the game's", {ds_keys[K_X], ds_keys[K_B], ds_keys[K_Y], ds_keys[K_SEL]}, 4'b1111);
        release_(K_Y); release_(K_B); release_(K_X); release_(K_SEL); wait_clk(8); check("... and touch mode stays", touch, 1);
        press(K_RIGHT); frames(5); release_(K_RIGHT);
        check("normal speed: 3 px/frame", cx, 128 + 15);
        press(K_A);                    check("A is the pen", pen, 1);
        check("A held back in touch mode", ds_keys[K_A], 0);
        release_(K_A);
        press(K_X);                    check("X reaches the game in touch mode", ds_keys[K_X], 1);
        release_(K_X);
        // Cursor Speed fast, slow
        setting(SET_DPAD_CURSOR_IDX, 3);   // Fast
        press(K_UP); frames(3); release_(K_UP);
        check("fast speed: 6 px/frame", cy, 96 - 18);
        setting(SET_DPAD_CURSOR_IDX, 1);   // Slow
        press(K_DOWN); frames(4); release_(K_DOWN);
        check("slow speed: 1 px/frame", cy, 96 - 14);
        combo(K_A);                    check("SELECT+A touch off", touch, 0);
        press(K_A);                    check("A reaches the game", ds_keys[K_A], 1);
        release_(K_A);
        combo(K_A);                    check("SELECT+A touch on", touch, 1);
        combo(K_A);                    check("SELECT+A touch off", touch, 0);
        check("layout untouched by the touch combos", layout, 0);
        // top only (layout 1, from stacked 0 -> SELECT+R): normal controls, touch kept but not applied
        combo(K_A);                    check("touch on in stacked", touch, 1);
        check("cursor shown after the toggle", cursor, 1);
        combo(K_R);                    check("top only", layout, 1);
        check("top only: no touch", touch, 0);
        check("top only: no cursor", cursor, 0);
        press(K_A);                    check("top only: A reaches the game", ds_keys[K_A], 1);
        check("top only: no pen", pen, 0);
        release_(K_A);
        press(K_RIGHT);                check("top only: the D-pad reaches the game", ds_keys[K_RIGHT], 1);
        release_(K_RIGHT);
        combo(K_R);                    check("bottom only", layout, 2);
        check("bottom only: touch mode back", touch, 1);
        combo(K_A);                    check("bottom only: touch off", touch, 0); check("bottom only: touch off, the layout stays", layout, 2);
        combo(K_A);                    check("bottom only: touch on", touch, 1); check("bottom only: touch on, the layout stays", layout, 2);
        // the Touch Toggle in top only shows the stacked screens, and top only again when touch mode is turned off (the maintainer,
        // 2026-12-17); a layout chosen meanwhile stays
        combo(K_L);                    check("top only, touch mode kept", {layout, touch}, {2'd1, 1'b0});
        combo(K_A);                    check("the toggle in top only: stacked, touch on", {layout, touch}, {2'd0, 1'b1});
        combo(K_A);                    check("touch off: top only again", {layout, touch}, {2'd1, 1'b0});
        combo(K_A);                    check("and again: stacked, touch on", {layout, touch}, {2'd0, 1'b1});
        combo(K_L);                    check("bottom only chosen, touch stays on", {layout, touch}, {2'd2, 1'b1});
        combo(K_A);                    check("touch off: the chosen layout stays", {layout, touch}, {2'd2, 1'b0});
        // the cursor hides 180 DS frames (3 s) after its last use
        combo(K_A);                    check("touch on again", touch, 1);
        frames(179); wait_clk(2);      check("cursor still shown at 179 frames", cursor, 1);
        frames(1); wait_clk(2);        check("cursor hidden at 180 frames", cursor, 0);
        press(K_UP); frames(1); release_(K_UP);
        check("moving shows the cursor again", cursor, 1);
        combo(K_A);                    check("touch off before analog", touch, 0);
        // analog sticks: ignored on the handheld (type 1), the left stick as the D-pad with type 3
        joy = 32'h8080_8010; frames(1); wait_clk(8);
        check("handheld: the stick is no D-pad", ds_keys[2], 0);
        ctype = 4'h3; joy = 32'h8080_8010; frames(1); wait_clk(8);
        check("analog: left stick left", ds_keys[2], 1);
        joy = 32'h8080_8050; frames(1); wait_clk(8);
        check("analog: hysteresis keeps left at 0x50", ds_keys[2], 1);
        joy = 32'h8080_8060; frames(1); wait_clk(8);
        check("analog: released at 0x60", ds_keys[2], 0);
        joy = 32'h8080_F080; frames(1); wait_clk(8);
        check("analog: left stick down", ds_keys[1], 1);
        joy = 32'h8080_8080; frames(1); wait_clk(8);
        // the right stick moves the cursor without touch mode: (0x7F - 32) / 8 = 11 px a frame
        begin
            integer x0;
            joy = 32'h80FF_8080; frames(1); wait_clk(8);    // (the sticks are sampled once a frame)
            x0 = cx; frames(2); wait_clk(4);
            check("right stick moves the cursor", cx, x0 + 22 > 255 ? 255 : x0 + 22);
            joy = 32'h8098_8080; frames(1); wait_clk(8);
            x0 = cx; frames(2); wait_clk(4);
            check("right stick inside the dead zone", cx, x0);
            joy = 32'h8080_8080; frames(1); wait_clk(8);
        end
        check("analog: cursor shown", cursor, 1);
        check("analog: no touch mode", touch, 0);
        press(13);                     check("R3 is the pen", pen, 1);
        release_(13);
        press(K_A);                    check("analog: A still reaches the game", ds_keys[K_A], 1);
        release_(K_A);
        combo(K_L);                    check("analog in top only", layout, 1);
        joy = 32'h80FF_8080; frames(1); wait_clk(8);
        begin
            integer x1;
            x1 = cx; frames(2); wait_clk(4);
            check("top only: the right stick does nothing", cx, x1);
        end
        press(13);                     check("top only: R3 no pen", pen, 0);
        release_(13);
        joy = 32'h8080_8080; ctype = 4'h1; frames(1); wait_clk(8);
        combo(K_L);                    check("stacked again", layout, 0);
        // The displayed cursor follows the controls in both rotated layouts.
        // The stored coordinates below are in DS space, before the scaler.
        begin
            int x0, y0;
            setting(SET_DPAD_CURSOR_IDX, 2);   // Normal
            setting(SET_SCREEN_MODE_IDX, 5);      // Rotate CCW (the old Left)
            press(K_UP); check("rotated: Up still reaches the game", ds_keys[3:0], 4'b0001);
            release_(K_UP);
            combo(K_A);
            x0 = cx; y0 = cy;
            press(K_UP); frames(1); release_(K_UP);
            check("Left rotation: D-pad Up is DS Right (x)", cx, x0 + 3);
            check("Left rotation: D-pad Up is DS Right (y)", cy, y0);
            combo(K_L);
            check("rotated bottom-only layout", layout, 2);
            setting(SET_SCREEN_MODE_IDX, 4);      // Rotate CW (the old Right)
            x0 = cx; y0 = cy;
            press(K_RIGHT); frames(1); release_(K_RIGHT);
            check("Right rotation: D-pad Right is DS Up (x)", cx, x0);
            check("Right rotation: D-pad Right is DS Up (y)", cy, y0 - 3);
            press(K_A);
            check("rotated pen follows cursor (x)", px, cx);
            check("rotated pen follows cursor (y)", py, cy);
            release_(K_A);
            combo(K_A);
            ctype = 4'h3;
            joy = 32'h00F0_8080; frames(1); wait_clk(8);  // screen delta (+10, -11)
            x0 = cx; y0 = cy;
            frames(1); wait_clk(8);
            check("Right rotation: right stick x", cx, x0 - 11);
            check("Right rotation: right stick y", cy, y0 - 10);
            setting(SET_SCREEN_MODE_IDX, 5);
            frames(1); wait_clk(8);
            x0 = cx; y0 = cy;
            frames(1); wait_clk(8);
            check("Left rotation: right stick x", cx, x0 + 11);
            check("Left rotation: right stick y", cy, y0 + 10);
            joy = 32'h8080_8080; ctype = 4'h1; frames(1); wait_clk(8);
            combo(K_R);
        end
        // Screen Mode crosses with the other settings
        setting(SET_SCREEN_MODE_IDX, 4);
        check("Screen Mode: Rotate CW", set_b[SET_SCREEN_MODE_BIT +: 3], 4);
        check("Screen Mode leaves both combos on", {set_b[SET_SELECT_ABXY_BIT], set_b[SET_SELECT_LR_BIT]}, 0);
        setting(SET_SCREEN_MODE_IDX, 0);
        // SELECT + L/R Off (A/B/X/Y on): SELECT, L and R reach the game, the layout stays; SELECT+Y still toggles touch
        setting(SET_SELECT_LR_IDX, 1);
        // (SELECT itself is still a combo key for A/B/X/Y: held back as before)
        press(K_SEL); press(K_L);
        check("L/R Off: L passes with SELECT", ds_keys[K_L], 1);
        release_(K_L); press(K_R);
        check("L/R Off: R passes with SELECT", ds_keys[K_R], 1);
        release_(K_R); release_(K_SEL); wait_clk(8);
        check("L/R Off: layout unchanged", layout, 0);
        press(K_SEL); press(K_A);      check("L/R Off: SELECT+A held back", ds_keys[K_A], 0);
        release_(K_A); release_(K_SEL); wait_clk(8);
        check("L/R Off: SELECT+A still toggles touch", touch, 1);
        combo(K_A);                    check("L/R Off: SELECT+A toggles touch off", touch, 0);
        // SELECT + A/B/X/Y Off (L/R on): A/B/X/Y reach the game with SELECT, touch stays; SELECT+R still steps on
        setting(SET_SELECT_LR_IDX, 0);
        setting(SET_SELECT_ABXY_IDX, 1);
        press(K_SEL); press(K_A);
        check("A/B/X/Y Off: A passes with SELECT", ds_keys[K_A], 1);
        release_(K_A); press(K_X);
        check("A/B/X/Y Off: X passes with SELECT", ds_keys[K_X], 1);
        release_(K_X); release_(K_SEL); wait_clk(8);
        check("A/B/X/Y Off: touch unchanged", touch, 0);
        combo(K_R);                    check("A/B/X/Y Off: SELECT+R still steps the layout", layout, 1);
        combo(K_L);                    check("A/B/X/Y Off: SELECT+L steps back", layout, 0);
        // both Off: SELECT, L, R and A reach the game, nothing changes
        setting(SET_SELECT_LR_IDX, 1);
        press(K_SEL); press(K_L);
        check("both Off: SELECT passes", ds_keys[K_SEL], 1);
        check("both Off: L passes", ds_keys[K_L], 1);
        release_(K_L); press(K_A);
        check("both Off: A passes with SELECT", ds_keys[K_A], 1);
        release_(K_A); release_(K_SEL); wait_clk(8);
        check("both Off: layout unchanged", layout, 0);
        check("both Off: touch unchanged", touch, 0);
        // gestures (A/B/X/Y in Touch Mode): one point a frame from the cursor, the pen up after the last
        setting(SET_SELECT_LR_IDX, 0);
        setting(SET_SELECT_ABXY_IDX, 0);
        combo(K_A);                    check("gestures: touch on", touch, 1);
        setting(SET_DPAD_CURSOR_IDX, 3);   // Fast: 6 px a frame
        press(K_LEFT_); frames(60); release_(K_LEFT_);
        press(K_UP); frames(40); release_(K_UP);
        check("gestures: cursor at the top left", cx * 256 + cy, 0);
        press(K_RIGHT); press(K_DOWN); frames(15); release_(K_RIGHT); release_(K_DOWN);   // (90, 90)
        setting(SET_B_IN_TOUCH_MODE_IDX, 7);    // Swipe Right
        setting(SET_X_IN_TOUCH_MODE_IDX, 2);    // Circle
        setting(SET_Y_IN_TOUCH_MODE_IDX, 4);    // Swipe Up
        setting(SET_A_IN_TOUCH_MODE_IDX, 3);    // Big Circle
        check("gestures: cursor", cx * 256 + cy, 90 * 256 + 90);
        press(K_B);                    check("Swipe Right: B held back", ds_keys[K_B], 0);
        check("Swipe Right: no pen before the frame", pen, 0);
        for (int k = 0; k <= 12; k++) begin
            frames(1); wait_clk(2);
            check("Swipe Right: pen down", pen, 1);
            check("Swipe Right: x", px, 90 + 8 * k);
            check("Swipe Right: y", py, 90);
            if (k == 2) release_(K_B);
        end
        frames(1); wait_clk(2);        check("Swipe Right: pen up after 96 px", pen, 0);
        check("Swipe Right: the cursor stays", cx, 90);
        check("Swipe Right: the pen back at the cursor", px, 90);
        // Circle: radius 24, 16 points from the top, clockwise, again while X is held
        begin
            int cxs[16] = '{0, 10, 16, 22, 24, 22, 16, 10, 0, -10, -16, -22, -24, -22, -16, -10};
            int bxs[16] = '{0, 18, 34, 44, 48, 44, 34, 18, 0, -18, -34, -44, -48, -44, -34, -18};
            press(K_X);
            for (int k = 0; k < 20; k++) begin
                frames(1); wait_clk(2);
                check("Circle: pen down", pen, 1);
                check("Circle: x", px, 90 + cxs[k % 16]);
                check("Circle: y", py, 90 - cxs[(k + 4) % 16]);
            end
            release_(K_X);
            for (int k = 20; k < 32; k++) begin
                frames(1); wait_clk(2);
                check("Circle: the loop finishes", pen, 1);
                check("Circle: x (finishing)", px, 90 + cxs[k % 16]);
            end
            frames(1); wait_clk(2);    check("Circle: pen up after the loop", pen, 0);
            // Big Circle (A): radius 48, 16 points from the top, clockwise, again while A is held
            press(K_A);
            for (int k = 0; k < 20; k++) begin
                frames(1); wait_clk(2);
                check("Big Circle: pen down", pen, 1);
                check("Big Circle: x", px, 90 + bxs[k % 16]);
                check("Big Circle: y", py, 90 - bxs[(k + 4) % 16]);
                if (k == 17) release_(K_A);
            end
            for (int k = 20; k < 32; k++) begin
                frames(1); wait_clk(2);
                check("Big Circle: the loop finishes", pen, 1);
                check("Big Circle: x (finishing)", px, 90 + bxs[k % 16]);
            end
            frames(1); wait_clk(2);    check("Big Circle: pen up after the loop", pen, 0);
            check("Big Circle: A held back", ds_keys[K_A], 0);
        end
        // a held button doesn't repeat a swipe; Swipe Up clamps at the top
        press(K_UP); frames(8); release_(K_UP);     // y 90 - 8 * 6 = 42
        press(K_Y);
        for (int k = 0; k <= 12; k++) begin
            frames(1); wait_clk(2);
            check("Swipe Up: y", py, 42 - 8 * k < 0 ? 0 : 42 - 8 * k);
        end
        frames(3); wait_clk(2);        check("Swipe Up: no repeat while held", pen, 0);
        release_(K_Y);
        // The other two swipe directions use the same 12-frame travel.
        setting(SET_A_IN_TOUCH_MODE_IDX, 5);    // Swipe Left, cursor (90,42)
        press(K_A);
        for (int k = 0; k <= 12; k++) begin
            frames(1); wait_clk(2);
            check("Swipe Left: pen down", pen, 1);
            check("Swipe Left: x", px, 90 - 8 * k < 0 ? 0 : 90 - 8 * k);
            check("Swipe Left: y", py, 42);
        end
        frames(1); wait_clk(2); check("Swipe Left: pen up", pen, 0);
        release_(K_A);
        setting(SET_B_IN_TOUCH_MODE_IDX, 6);    // Swipe Down
        press(K_B);
        for (int k = 0; k <= 12; k++) begin
            frames(1); wait_clk(2);
            check("Swipe Down: pen down", pen, 1);
            check("Swipe Down: x", px, 90);
            check("Swipe Down: y", py, 42 + 8 * k);
        end
        frames(1); wait_clk(2); check("Swipe Down: pen up after 96 px", pen, 0);
        release_(K_B);
        // Rub (the maintainer 2026-12-15): a 2 px triangle over 8 points, x and y out of phase, repeating while held
        setting(SET_B_IN_TOUCH_MODE_IDX, 8);
        begin
            int cursor;                            // (the cursor stays; the pen moves around it)
            cursor = cx;
            check("Rub: touch mode is on", touch, 1);
            check("Rub: not top only", layout, 0);
            frames(1); wait_clk(2);        // (fb_q takes the release before the press counts as new)
            press(K_B);
            frames(1); wait_clk(4);
            check("Rub: the pen is down on the first frame", pen, 1);
            for (int k = 0; k < 12; k++) begin
                frames(1); wait_clk(2);
                // the wiggle is 3 px each way and out of phase between the axes; its exact phase is the RTL's
                // g_step, which the takeover resets, so check the magnitude and that x and y differ
                check($sformatf("Rub %0d: pen down", k), pen, 1);
                // the triangle: 0 ±1 ±2 px, y the other way, so the pen never sits further than 2 px out
                check($sformatf("Rub %0d: x within 2 px of the cursor", k),
                      px == cursor || px == cursor + 1 || px == cursor + 2 || px == cursor - 1 ||
                      px == cursor - 2, 1);
                check($sformatf("Rub %0d: y within 2 px of 42", k),
                      py == 42 || py == 43 || py == 44 || py == 41 || py == 40, 1);
                check($sformatf("Rub %0d: the cursor stays", k), cx, cursor);
            end
            release_(K_B); frames(10); wait_clk(2);  // (it ends at the loop's 8th point, as a circle's does)
            check("Rub: pen up once released", pen, 0);
        end
        // a press takes the running gesture over: a Big Circle held, then Rub on another button
        setting(SET_A_IN_TOUCH_MODE_IDX, 3);       // Big Circle on A
        setting(SET_B_IN_TOUCH_MODE_IDX, 8);       // Rub on B
        begin
            int cursor;
            cursor = cx;
            press(K_A); frames(2); wait_clk(2);
            check("takeover: the circle's pen is down", pen, 1);
            press(K_B); frames(1); wait_clk(2);
            check("takeover: Rub interrupts the circle", px <= cursor + 2 && px >= cursor - 2, 1);
            check("takeover: Rub's y is within 2 px", py <= 44 && py >= 40, 1);
            release_(K_B); release_(K_A); frames(10); wait_clk(2);  // (Rub repeats; it ends at its 8th point)
            check("takeover: the pen goes up", pen, 0);
        end
        // Blow (2026-12-28): the microphone hears it while the button is held in touch mode; no pen, and the game doesn't get the button
        setting(SET_B_IN_TOUCH_MODE_IDX, 9);
        check("Blow: silent", blow, 0);
        frames(200); wait_clk(2); check("Blow: the cursor hidden before it", cursor, 0);
        press(K_B); frames(2); wait_clk(2);
        check("Blow: the cursor shows", cursor, 1); check("Blow: B blows", blow, 1); check("Blow: no pen", pen, 0); check("Blow: B held back", ds_keys[K_B], 0);
        press(K_A); frames(2); wait_clk(2);
        check("Blow: a gesture beside it", {pen, blow}, 3);
        release_(K_A); release_(K_B); wait_clk(2); check("Blow: silent once released", blow, 0);
        frames(18); wait_clk(2); check("Blow: the circle is over", pen, 0);
        setting(SET_B_IN_TOUCH_MODE_IDX, 8); press(K_B); check("Blow: Rub doesn't blow", blow, 0); release_(K_B); frames(12); wait_clk(2);
        setting(SET_B_IN_TOUCH_MODE_IDX, 1); press(K_B); check("Blow: Touch doesn't blow", blow, 0); release_(K_B);
        setting(SET_B_IN_TOUCH_MODE_IDX, 9);
        combo(K_A); press(K_B); wait_clk(2);
        check("Blow: silent with touch mode off", blow, 0); check("Blow: B reaches the game with touch mode off", ds_keys[K_B], 1);
        release_(K_B); combo(K_A); fw(14); press(K_B); wait_clk(2);
        check("Blow: Mark Points runs", tp_setup, 1); check("Blow: silent in Mark Points", blow, 0);
        release_(K_B); fw(15); check("Blow: Mark Points over", tp_setup, 0); check("Blow: touch mode still on", touch, 1);
        setting(SET_B_IN_TOUCH_MODE_IDX, 8);
        // Button: the button reaches the game in touch mode, no pen
        setting(SET_A_IN_TOUCH_MODE_IDX, 0);
        press(K_A); frames(1); wait_clk(2);
        check("Button: A reaches the game", ds_keys[K_A], 1);
        check("Button: no pen", pen, 0);
        release_(K_A);
        frames(1); wait_clk(2);
        check("rotated gestures: touch on", touch, 1); check("rotated gestures: stacked", layout, 0);
        // Screen Rotation and the gestures (2026-11-29): a swipe goes the way it reads on the turned screen. Screen
        // directions clockwise Up 0, Right 1, Down 2, Left 3; Left rotation: DS = screen + 1, Right: screen - 1 (as
        // the D-pad above). A's swipe at its third point (16 px), each rotation x direction; and the firmware's kind
        begin
            int cwk[4] = '{0, 3, 2, 1};              // kind 4 Up, 5 Left, 6 Down, 7 Right -> clockwise index
            int ddx[4] = '{0, 1, 0, -1}, ddy[4] = '{-1, 0, 1, 0};
            int x0, y0, d;
            for (int r = 0; r < 3; r++) begin
                setting(SET_SCREEN_MODE_IDX, r == 0 ? 0 : r == 1 ? 5 : 4);   // Rotate CCW / Rotate CW
                for (int sk = 4; sk < 8; sk++) begin
                    setting(SET_A_IN_TOUCH_MODE_IDX, sk);
                    d = (cwk[sk - 4] + (r == 1 ? 1 : r == 2 ? 3 : 0)) % 4;
                    check($sformatf("rotation %0d swipe %0d: firmware kind", r, sk), fw_set[3:0], sk);
                    x0 = cx; y0 = cy;
                    press(K_A); frames(3); wait_clk(2);
                    check($sformatf("rotation %0d swipe %0d: pen down", r, sk), pen, 1);
                    check($sformatf("rotation %0d swipe %0d: x", r, sk), px, x0 + 16 * ddx[d]);
                    check($sformatf("rotation %0d swipe %0d: y", r, sk), py, y0 + 16 * ddy[d]);
                    release_(K_A); frames(12); wait_clk(2);
                    check($sformatf("rotation %0d swipe %0d: ends", r, sk), pen, 0);
                end
                // a circle keeps its kind and its points (a turn keeps it clockwise)
                setting(SET_A_IN_TOUCH_MODE_IDX, 2);
                check($sformatf("rotation %0d: the firmware's rotation", r), fw_set[21:20], r);
                x0 = cx; y0 = cy;
                press(K_A); frames(2); wait_clk(2);
                check($sformatf("rotation %0d circle: x", r), px, x0 + 10);
                check($sformatf("rotation %0d circle: y", r), py, y0 - 22);
                release_(K_A); frames(16); wait_clk(2);
            end
            setting(SET_A_IN_TOUCH_MODE_IDX, 0);
            check("rotation off again: A Button", fw_set[2:0], 0);
        end
        // Screen Toggle 2, the old L3 option (left the menu 2026-12-01): a saved 2 acts as Off. (Cursor Toggle off from
        // here: SELECT and A/B/X/Y plain buttons)
        for (int i = 0; i < 3 && layout != 0; i++) combo(K_R);
        setting(SET_SELECT_ABXY_IDX, 1);
        setting(SET_SELECT_LR_IDX, 2);
        check("saved L3: 2 bits", set_b[SET_SELECT_LR_BIT +: 2], 2);
        press(12); release_(12);       check("saved L3: no layout change", layout, 0);
        press(K_SEL); press(K_R);      check("saved L3: SELECT+R reaches the game", ds_keys[K_R], 1);
        release_(K_R); release_(K_SEL); check("saved L3: SELECT+R no layout change", layout, 0);
        ctype = 4'h3; frames(1); wait_clk(8);
        press(13);                     check("saved L3: R3 is still the pen", pen, 1);
        release_(13);
        ctype = 4'h1; frames(1); wait_clk(8);
        setting(SET_SELECT_LR_IDX, 0);
        press(12); release_(12);       check("SELECT + L/R: L3 no layout change", layout, 0);
        combo(K_R);                    check("SELECT + L/R again", layout, 1);
        // ---- SELECT + L + R: the reset (2026-12-15)
        check("reset setup: top only", layout, 1);
        combo3();                      check("reset: stacked", layout, 0);
        combo(K_R); combo(K_R);        check("two steps: bottom only", layout, 2);
        combo3();                      check("reset: stacked again", layout, 0);
        combo3();                      check("SELECT + L + R: back to the bottom screen", layout, 2);
        combo3();                      check("... and stacked", layout, 0);
        combo(K_R); combo3();          check("top only, then stacked", layout, 0);
        combo3();                      check("SELECT + L + R: back to the top screen", layout, 1);
        combo3();                      check("... and stacked", layout, 0);
        // the pair pressed together is one reset and no layout step from either shoulder
        combo(K_R);                    check("no-step setup: top only", layout, 1);
        keys[K_SEL] = 1; keys[K_L] = 1; keys[K_R] = 1; wait_clk(8);
        release_(K_L); release_(K_R); release_(K_SEL); wait_clk(8);
        check("SELECT + L + R together: the reset, not a step", layout, 0);
        // and staggered (on hardware twice: "select+l or select+r triggers before select+l+r", then
        // "still wonky ... trigger on RELEASE instead"): L's step is pending, not applied, until the shoulders
        // come up, and R joining cancels it however long after L it arrives
        combo(K_R);                    check("stagger setup: top only", layout, 1);
        keys[K_SEL] = 1; keys[K_L] = 1; wait_clk(4);
        check("SELECT + L alone: the step waits for the release", layout, 1);
        keys[K_R] = 1; frames(3); wait_clk(2);          // R joins three frames after L: still one reset
        release_(K_L); release_(K_R); release_(K_SEL); wait_clk(8);
        check("SELECT + L then R: the reset, not a step", layout, 0);
        // and a shoulder alone still acts, on its release
        combo(K_L);                    check("SELECT + L alone acts on the release", layout, 2);
        combo3();                      check("reset again", layout, 0);
        // ---- Close Lid (2026-12-17): open at the start, its own bit, and back
        check("Close Lid: open at the start", set_b[SET_CLOSE_LID_BIT], 0);
        setting(SET_CLOSE_LID_IDX, 1);   check("Close Lid: closed", set_b[SET_CLOSE_LID_BIT], 1);
        check("Close Lid: Mark Points untouched", set_b[SET_SETUP_POINTS_BIT], 0);
        setting(SET_CLOSE_LID_IDX, 0);   check("Close Lid: open again", set_b[SET_CLOSE_LID_BIT], 0);
        // ---- Screen Mode: all seven options write and read back
        for (int m = 0; m < 7; m++) begin
            setting(SET_SCREEN_MODE_IDX, m);
            check($sformatf("Screen Mode %0d crosses", m), set_b[SET_SCREEN_MODE_BIT +: 3], m);
        end
        setting(SET_SCREEN_MODE_IDX, 0);
        check("Default: no rotation", screen_rotation, 0); check("Default: no PiP", pip_on, 0);
        setting(SET_SCREEN_MODE_IDX, 4);
        check("Rotate CW is the old Right", screen_rotation, 2); check("Rotate CW: no PiP", pip_on, 0);
        setting(SET_SCREEN_MODE_IDX, 5);
        check("Rotate CCW is the old Left", screen_rotation, 1); check("Rotate CCW: no PiP", pip_on, 0);
        setting(SET_SCREEN_MODE_IDX, 1);
        check("Show Screen Gap: no PiP", pip_on, 0); check("Show Screen Gap: no rotation", screen_rotation, 0);
        // ---- Picture in Picture (one option, the maintainer 2026-12-21; the buttons in full: pip_ctl_test.py)
        setting(SET_SCREEN_MODE_IDX, 2);
        check("PiP is on", pip_on, 1);  check("PiP starts bottom center, opaque, shown, top large", {pip_pos, pip_alpha, pip_show, focus_bot}, 8'b001_000_1_0);
        combo(K_R);                    check("PiP: SELECT+R swaps", {focus_bot, pip_pos, layout}, {1'b1, 3'd1, 2'd0});
        combo(K_L);                    check("PiP: SELECT+L swaps", focus_bot, 0);
        combo(K_RIGHT);                check("PiP: SELECT+Right, bottom right", pip_pos, 0);
        combo(K_LEFT_); combo(K_LEFT_); check("PiP: SELECT+Left, bottom left", pip_pos, 2);
        combo(K_RIGHT);                check("PiP: SELECT+Right, bottom center", pip_pos, 1);
        combo(K_RIGHT);                check("PiP: back to bottom right", pip_pos, 0);
        combo(K_START);                check("PiP: SELECT+START, 25%", pip_alpha, 1);
        repeat (4) combo(K_START);     check("PiP: SELECT+START, round to none", pip_alpha, 0);
        combo3();                      check("PiP: SELECT+L+R hides, no swap", {pip_show, focus_bot, pip_pos}, {1'b0, 1'b0, 3'd0});
        combo(K_LEFT_);                check("PiP hidden: no step", pip_pos, 0);
        combo3();                      check("PiP: shown at its place", {pip_show, pip_pos}, {1'b1, 3'd0});
        setting(SET_SELECT_ABXY_IDX, 0);
        // the Touch Toggle with the small bottom screen hidden shows it, and hides it when touch mode is turned off
        if (touch) combo(K_A);
        combo3();                      check("PiP: hidden, touch off", {pip_show, touch}, 2'b00);
        combo(K_A);                    check("PiP: the toggle shows the small screen", {pip_show, pip_pos, touch}, {1'b1, 3'd0, 1'b1});
        combo(K_A);                    check("PiP: touch off hides it", {pip_show, touch}, 2'b00);
        combo(K_A); combo(K_UP);       check("PiP: moved meanwhile", {pip_pos, touch}, {3'd7, 1'b1});
        combo(K_A);                    check("PiP: touch off, it stays", {pip_show, pip_pos, touch}, {1'b1, 3'd7, 1'b0});
        setting(SET_SCREEN_MODE_IDX, 3); check("a saved PiP: Top Screen is PiP", {pip_on, pip_show, focus_bot}, 3'b110);
        // ---- Focused Screen: SELECT + L / R swap, L + R hides or shows the other one; the D-pad stays the game's
        setting(SET_SCREEN_MODE_IDX, 6); check("Focused Screen: no PiP", {pip_on, focus_on}, 2'b01);
        combo(K_R);                    check("Focused: swapped", {focus_bot, layout}, 3'b100);
        combo(K_LEFT_);                check("Focused: no PiP step", pip_pos, 7);
        combo3();                      check("Focused: SELECT+L+R hides the other one, no swap", {pip_show, focus_bot}, 2'b01);
        combo(K_R);                    check("Focused: one screen, swapped", {pip_show, focus_bot, layout}, {2'b00, 2'd0});
        combo3();                      check("Focused: both again", {pip_show, focus_bot}, 2'b10);
        setting(SET_SCREEN_MODE_IDX, 0);
        check("Default again: PiP off", pip_on, 0);
        // Screen Mode outranks Fill Single Screen (the maintainer 2026-12-15): a PiP option is PiP with Fill on, and Fill
        // is ignored for the frame; with no PiP option Fill still serves the normal single-screen layouts
        setting(SET_ASPECT_RATIO_IDX, 1);
        setting(SET_SCREEN_MODE_IDX, 2);   check("Fill on: PiP still on", pip_on, 1);
        check("Fill on with PiP: the video's fill is ignored", video_fill, 0);
        setting(SET_SCREEN_MODE_IDX, 3);   check("saved PiP: Top Screen with Fill on", pip_on, 1);
        setting(SET_SCREEN_MODE_IDX, 0);   check("Default with Fill on: fill serves the layouts", video_fill, 1);
        setting(SET_SCREEN_MODE_IDX, 4);   check("Rotate CW with Fill on: fill serves the layouts", video_fill, 1);
        setting(SET_SCREEN_MODE_IDX, 0);
        setting(SET_ASPECT_RATIO_IDX, 0);
        check("Fill off: no fill", video_fill, 0);
            // ---- the firmware's point and contact reach the pen, only at pen_take, together
        if (!fpt) begin press(K_SEL); press(K_A); release_(K_A); release_(K_SEL); end   // Touch Toggle: touch mode on
        check("touch mode is on for the point test", fpt, 1);
        @(posedge clk) begin pt_we1 <= 1; pt_wd <= 1 << 8 | 8'd200 << 16 | 8'd150 << 24; end
        @(posedge clk) begin pt_we1 <= 0; pt_wd <= 0; end
        wait_clk(4);
        check("before pen_take: no contact", fpen, 0); check("before pen_take: the old point", fpx, 128);
        @(posedge clk) pt_take <= 1; @(posedge clk) pt_take <= 0; wait_clk(2);
        check("the pen is down", fpen, 1); check("the point's x", fpx, 200); check("the point's y", fpy, 150);
        // ---- Touch: Mark Points: the check's value is the bit the firmware sees;
        // write 1 bit 14 starts setup, bit 15 or a SELECT combo ends it (the walk itself: walk_test.py)
        setting(SET_SELECT_ABXY_IDX, 0);             // Touch Toggle on, so the combos are live
        begin
            check("Mark Points: off by default", fw_set[18], 0);
            setting(SET_SETUP_POINTS_IDX, 1);        check("Mark Points: on is seen", fw_set[18], 1);
            setting(SET_SETUP_POINTS_IDX, 1);        check("Mark Points: on again changes nothing", fw_set[18], 1);
            setting(SET_SETUP_POINTS_IDX, 0);        check("Mark Points: off is seen", fw_set[18], 0);
            check("Mark Points: nothing starts without the firmware", tp_setup, 0);
        end
        if (touch) combo(K_A);
        check("touch mode off before setup", touch, 0);
        fw(14);                                      check("setup runs", tp_setup, 1); check("setup: touch mode on", touch, 1);
        check("setup: the firmware sees it run", fw_set[22], 1);
        setting(SET_X_IN_TOUCH_MODE_IDX, 0); setting(SET_DPAD_CURSOR_IDX, 0);
        press(K_X); press(K_UP); press(K_START);
        check("setup: a button set to None is held back", fw_keys[K_X], 0);
        check("setup: START is held back", fw_keys[K_START], 0); check("setup: the firmware sees START", fw_set[19], 1);
        check("setup with D-Pad Cursor None: the D-pad is held back", fw_keys[K_UP], 0);
        release_(K_X); release_(K_UP); release_(K_START);
        setting(SET_DPAD_CURSOR_IDX, 2);
        ctype = 4'h3; keys[13] = 1; wait_clk(40);    check("setup: R3 is no pen", pen, 0);
        keys[13] = 0; ctype = 4'h0; wait_clk(40);
        begin                                        // setup shows the screen upright: the D-pad isn't turned
            int cy0;
            setting(SET_SCREEN_MODE_IDX, 4); cy0 = cy; press(K_UP); frames(1); wait_clk(2);
            check("setup with Rotate CW: Up is up", cy, cy0 - 3); release_(K_UP); setting(SET_SCREEN_MODE_IDX, 0);
        end
        combo(K_R);                                  check("setup: SELECT + R cancels it", tp_setup, 0);
        check("setup: SELECT + R did its normal thing", layout, 1);
        fw(14);                                      check("setup in top only: touch works", touch, 1);
        combo3();                                    check("setup: SELECT + L + R cancels it", tp_setup, 0); check("setup: ... from top only: stacked", layout, 0);
        fw(14); combo3();                            check("setup from the stacked screens: they stay", {tp_setup, layout}, 0);
        check("setup: SELECT + L + R reset the layout", layout, 0);
        check("setup: a cancel leaves touch mode on", touch, 1);
        fw(14); fw(15);                              check("setup: the firmware ends it", tp_setup, 0);
        check("setup: ending did not step the layout", layout, 0); check("setup: touch mode stays on", touch, 1);
        fw(14); combo(K_A);                          check("setup: Touch Toggle cancels it", tp_setup, 0);
        check("setup: Touch Toggle turned touch mode off", touch, 0);
        // Screen Toggle Off: the shoulders reach the game, so SELECT + L + R is no combo there
        setting(SET_SELECT_LR_IDX, 1);
        press(K_SEL); press(K_L); press(K_R); wait_clk(8);
        check("L/R Off: L passes with SELECT", ds_keys[K_L], 1);
        check("L/R Off: R passes with SELECT", ds_keys[K_R], 1);
        release_(K_R); release_(K_L); release_(K_SEL); wait_clk(8);
        check("L/R Off: SELECT + L + R changes nothing", layout, 0);
        setting(SET_SELECT_LR_IDX, 0);
        // ---- Touch: D-Pad Cursor None (the maintainer 2026-12-15): the D-pad reaches the game instead of driving the
        // cursor; the buttons that touch are still held back
        setting(SET_DPAD_CURSOR_IDX, 0);             // None
        check("D-Pad Cursor: 0 crosses", set_b[SET_DPAD_CURSOR_BIT +: 2], 0);
        if (!touch) combo(K_A);                     // (leaving setup no longer turns touch mode off, so the
        check("touch on for the D-pad test", touch, 1);   // state above may already be on)
        begin
            int cy0;
            cy0 = cy;                       // (not "int cy0 = cy": Verilator takes that at time 0)
            press(K_UP); frames(2); wait_clk(2);
            check("D-Pad None: Up reaches the game", ds_keys[K_UP], 1);
            release_(K_UP); wait_clk(2);
            check("D-Pad None: the cursor does not move", cy, cy0);
            setting(SET_DPAD_CURSOR_IDX, 2);         // Normal
            cy0 = cy;
            press(K_UP); frames(2); wait_clk(2);
            check("D-Pad Normal: Up is held back", ds_keys[K_UP], 0);
            release_(K_UP); wait_clk(2);
            check("D-Pad Normal: the cursor moves up", cy != cy0, 1);
        end
        combo(K_A);                                  check("touch off again", touch, 0);
        setting(SET_DPAD_CURSOR_IDX, 2);
        if (errors == 0) $display("TEST PASSED"); else $display("TEST FAILED (%0d)", errors);
        $finish;
    end
endmodule
