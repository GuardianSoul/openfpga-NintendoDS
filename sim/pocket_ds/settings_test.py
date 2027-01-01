#!/usr/bin/env python3
"""Core Settings test (tb_settings.sv), then planted bugs it must catch.

    sim/pocket_ds/settings_test.py

Checks first that rtl/pocket/nds_settings.svh is current with
tools/ds/settings.py.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
TOOLS = Path(os.environ.get('TOOLS', Path.cwd() / 'build/tools/oss-cad-suite/bin'))
SRCS = ['rtl/pocket/nds_cdc.sv', 'rtl/pocket/psx_pocket_pad_combo.sv', 'rtl/pocket/nds_controls.sv',
        'sim/pocket_ds/tb_settings.sv']
# (file, old, new): each must make the test fail
F = 'rtl/pocket/nds_controls.sv'
MUTANTS = [
    # Blow leaves the cursor hidden (it shows as a microphone meanwhile, 2026-12-28)
    (F, "&& (shown || blow);", "&& shown;"),
    # Blow: another code; in any mode; in Mark Points; draws a gesture; the button kept by the game (in the shared line below)
    (F, "assign g_blow[gi] = gest[4 * gi + 3] && gest[4 * gi];", "assign g_blow[gi] = gest[4 * gi + 3];"),
    (F, "assign g_blow[gi] = gest[4 * gi + 3] && gest[4 * gi];", "assign g_blow[gi] = gest[4 * gi];"),
    (F, "blow <= !reset && touch && !setup && |(fb & g_blow);", "blow <= !reset && !setup && |(fb & g_blow);"),
    (F, "blow <= !reset && touch && !setup && |(fb & g_blow);", "blow <= !reset && touch && |(fb & g_blow);"),
    (F, "!= 4'd1 && !g_blow[gi];", "!= 4'd1;"),
    (F, "assign g_on[gi] = gest[4 * gi +: 4] != 4'd0 || setup;", "assign g_on[gi] = gest[4 * gi +: 4] != 4'd0 && !g_blow[gi] || setup;"),
    ('rtl/pocket/nds_controls.sv', "wire c_touch = combos[3];", "wire c_touch = combos[2];"),
    # the two SELECT switches (#746): SELECT + A always off; L/R never off; SELECT + A never off; the switches crossed. All four face buttons again
    ('rtl/pocket/nds_controls.sv', ".combo_enable({2'b00, !combo_sel[1], 1'b0, {2{!combo_sel[0]}}})",
     ".combo_enable({4'b0000, {2{!combo_sel[0]}}})"),
    ('rtl/pocket/nds_controls.sv', ".combo_enable({2'b00, !combo_sel[1], 1'b0, {2{!combo_sel[0]}}})",
     ".combo_enable({2'b00, !combo_sel[1], 1'b0, 2'b11})"),
    ('rtl/pocket/nds_controls.sv', ".combo_enable({2'b00, !combo_sel[1], 1'b0, {2{!combo_sel[0]}}})",
     ".combo_enable({4'b0010, {2{!combo_sel[0]}}})"),
    ('rtl/pocket/nds_controls.sv', ".combo_enable({2'b00, !combo_sel[1], 1'b0, {2{!combo_sel[0]}}})",
     ".combo_enable({2'b00, !combo_sel[0], 1'b0, {2{!combo_sel[1]}}})"),
    ('rtl/pocket/nds_controls.sv', ".combo_enable({2'b00, !combo_sel[1], 1'b0, {2{!combo_sel[0]}}})",
     ".combo_enable({{4{!combo_sel[1]}}, {2{!combo_sel[0]}}})"),
    ('rtl/pocket/nds_controls.sv', "assign pen = touch && (g_vis || |(fb & g_pen)) || pen_ana;",
     "assign pen = touch && g_vis || pen_ana;"),
    # gestures (A/B/X/Y in Touch Mode): Button held back; a circle that doesn't repeat while held; an 80 px
    # swipe; a wrong circle point; no clamp at the top; a swipe repeated while held; the pen at the cursor
    ('rtl/pocket/nds_controls.sv', "assign g_on[gi] = gest[4 * gi +: 4] != 4'd0 || setup;", "assign g_on[gi] = 1'b1;"),
    # setup no longer holds a Button-set face button back from the game (on NDSPlay058sm7)
    ('rtl/pocket/nds_controls.sv', "!= 4'd0 || setup;", "!= 4'd0;"),
    ('rtl/pocket/nds_controls.sv', "g_act <= (g_circle || g_rub) && fb[g_btn];", "g_act <= 1'b0;"),
    ('rtl/pocket/nds_controls.sv', "g_circle ? 4'd15 : 4'd12", "g_circle ? 4'd15 : 4'd11"),
    # Circle at r 12, the size before the maintainer's 2026-11-06 change
    ('rtl/pocket/nds_controls.sv', "s_x = {sin12(g_step), 1'b0}", "s_x = sin12(g_step)"),
    # Big Circle (r 48, 16 points): a wrong point, the loop cut at 8 points, half the radius
    ('rtl/pocket/nds_controls.sv', "3'd2: m = 7'd34;", "3'd2: m = 7'd33;"),
    ('rtl/pocket/nds_controls.sv', "wire g_end = g_step == (g_rub ? 4'd7 : g_circle ? 4'd15", "wire g_end = g_step == (g_rub ? 4'd7 : g_circle ? (g_big ? 4'd7 : 4'd15)"),
    ('rtl/pocket/nds_controls.sv', "wire signed [7:0] c_x = g_big ? sin48(g_step)", "wire signed [7:0] c_x = g_big ? sin48(g_step) >>> 1"),
    ('rtl/pocket/nds_controls.sv', "3'd3: m = 5'd11;", "3'd3: m = 5'd10;"),
    ('rtl/pocket/nds_controls.sv', "q_y = py[9] ? 8'd0", "q_y = py[9] ? py[7:0]"),
    ('rtl/pocket/nds_controls.sv', "wire [3:0] g_new = fb & ~fb_q & g_gest;", "wire [3:0] g_new = fb & g_gest;"),
    ('rtl/pocket/nds_controls.sv', "dpad == 2'd3 ? 8'd6 : 8'd3", "dpad == 2'd3 ? 8'd3 : 8'd3"),
    # the setting's value taken only from the low byte (#253: on hardware it
    # arrives byte-swapped and the settings never changed)
    ('sim/pocket_ds/tb_settings.sv', "set_v = (bridge_wr_data[3:0] | bridge_wr_data[27:24])", "set_v = (bridge_wr_data[3:0])"),
    ('rtl/pocket/nds_controls.sv', "else if (act_n) layout <= layout == 2'd2 ? 2'd0 : layout + 1'b1;",
     "else if (act_n) layout <= layout == 2'd1 ? 2'd0 : layout + 1'b1;"),
    ('rtl/pocket/nds_controls.sv', "else if (act_p) layout <= layout == 2'd0 ? 2'd2 : layout - 1'b1;",
     "else if (act_p) layout <= layout == 2'd2 ? 2'd0 : layout + 1'b1;"),
    ('sim/pocket_ds/tb_settings.sv', "SET_DPAD_CURSOR_IDX:   set_a[SET_DPAD_CURSOR_BIT +: SET_DPAD_CURSOR_W]",
     "SET_DPAD_CURSOR_IDX:   set_a[SET_SELECT_LR_BIT +: SET_DPAD_CURSOR_W]"),
    # top only (2026-10-28): touch applied anyway
    ('rtl/pocket/nds_controls.sv', "assign touch = touch_on && !top_only;", "assign touch = touch_on;"),
    # the Touch Toggle while the bottom screen is hidden (2026-12-17): not shown; not put back; put back over a layout
    # chosen meanwhile; PiP's small screen not shown, not hidden again
    (F, "if (two_on) pip_hid <= 0; else layout <= 2'd0;", "if (pip_on) pip_hid <= 0;"),
    (F, "if (back_top) layout <= 2'd1;", ""),
    (F, "if (act_n || act_p || act_r || dp_go || st_go || set_new && layout_set != layout_q) begin", "if (0) begin"),
    (F, "if (two_on) pip_hid <= 0; else layout <= 2'd0;", "if (!two_on) layout <= 2'd0;"),
    (F, "if (back_hid) pip_hid <= 1;", ""),
    # the sticks: taken from any controller type; no hysteresis; the right stick ignoring the dead zone
    ('rtl/pocket/nds_controls.sv', "ana1 <= apf_type == 4'h3;", "ana1 <= 1'b1;"),
    ('rtl/pocket/nds_controls.sv', "sdir[LEFT]  <= sdir[LEFT]  ? lx < 5'd11 : lx < 5'd8;", "sdir[LEFT]  <= lx < 5'd8;"),
    ('rtl/pocket/nds_controls.sv', "rate = m > 4'd4 ? m - 4'd4 : 4'd0;", "rate = m;"),
    ('rtl/pocket/nds_controls.sv', "wire pen_ana = ana && !top_only && !setup && buttons[R3];", "wire pen_ana = ana && !setup && buttons[R3];"),
    # Screen Rotation and the swipes (2026-11-29): left and right crossed; rotation ignored; circles turned as well
    ('rtl/pocket/nds_controls.sv', "(rotate_right ? 2'd1 : rotate_left ? 2'd3 : 2'd0)", "(rotate_right ? 2'd3 : rotate_left ? 2'd1 : 2'd0)"),
    ('rtl/pocket/nds_controls.sv', "(rotate_right ? 2'd1 : rotate_left ? 2'd3 : 2'd0)", "2'd0"),
    ('rtl/pocket/nds_controls.sv', "k[2] ? k[1:0] + (rotate_right", "1'b1 ? k[1:0] + (rotate_right"),
    ('rtl/pocket/nds_controls.sv', "g_act <= 1; g_kind <= gest_r[4 * g_sel +: 4];", "g_act <= 1; g_kind <= gest[4 * g_sel +: 4];"),
    # Screen Mode (2026-12-15): the rotations crossed; a PiP option that stays on while rotated or filled;
    # the ring's ends; the reset repeating while held; the reset not winning over a shoulder; the hide toggle
    # forgetting the corner; and the pair never firing
    # (Screen Mode's own derivation lives in core_top_ds.sv, which this bench does not compile: tb_settings copies
    # the crossing and the derivation, and the mutants below plant the bugs in that copy. core_top_ds's side is
    # covered by tb_ds_pocket's +mode=N.)
    # Touch: D-Pad Cursor (the maintainer 2026-12-15): None still holding the D-pad back, None still stepping
    ('rtl/pocket/nds_controls.sv', "dpad == 2'd0 && !setup ? 4'h0 : 4'hF", "4'hF"),
    ('rtl/pocket/nds_controls.sv', "dpad == 2'd0 ? 8'd0 :", "dpad == 2'd0 ? 8'd3 :"),
    # Screen Mode outranks Fill Single Screen (the maintainer 2026-12-15): the old Fill gate on pip_on, and fill not being
    # ignored while PiP runs
    ('sim/pocket_ds/tb_settings.sv', "wire pip_on = screen_mode == 3'd2 || screen_mode == 3'd3;",
     "wire pip_on = (screen_mode == 3'd2 || screen_mode == 3'd3) && !set_b[SET_ASPECT_RATIO_BIT];"),
    ('sim/pocket_ds/tb_settings.sv', "wire video_fill = set_b[SET_ASPECT_RATIO_BIT] && !pip_on;",
     "wire video_fill = set_b[SET_ASPECT_RATIO_BIT];"),
    # Touch: Mark Points: the pen's contact without its point's latch; the firmware's start or end ignored; a combo
    # that doesn't cancel it; START, the D-pad (D-Pad Cursor None) or R3 reaching the game; the turned D-pad; ending
    # setup turning touch mode off; top only's "no touch" applied in setup
    (F, "if (pen_take) begin pen_yx <= g_yx;", "if (pen_take) pen_q <= g_act && touch || pen_ana; begin pen_yx <= g_yx;"),
    (F, "pen_q <= g_act && touch || pen_ana; end", "pen_q <= pen_ana; end"),
    (F, "wire set_start = io_we1 && io_wd[14];", "wire set_start = 1'b0;"),
    (F, "else if (io_we1 && io_wd[15] || act_n || act_p || act_r) setup <= 0;", "else if (act_n || act_p || act_r) setup <= 0;"),
    (F, "else if (io_we1 && io_wd[15] || act_n || act_p || act_r) setup <= 0;", "else if (io_we1 && io_wd[15]) setup <= 0;"),
    (F, "else if (io_we1 && io_wd[15] || act_n || act_p || act_r) setup <= 0;", "else if (io_we1 && io_wd[15] || act_n || act_p || act_r) begin setup <= 0; touch_on <= 0; end"),
    (F, "touch_on <= !touch_on || top_only; setup <= 0;", "touch_on <= !touch_on || top_only;"),
    (F, "keys & ~{setup, 7'd0,", "keys & ~{8'd0,"),
    (F, "dpad == 2'd0 && !setup ? 4'h0", "dpad == 2'd0 ? 4'h0"),
    (F, "!top_only && !setup && buttons[R3]", "!top_only && buttons[R3]"),
    (F, "rotation == 2'd2 && !setup;", "rotation == 2'd2;"),
    (F, "wire top_only = !setup && (", "wire top_only = ("),
    # the shoulders: L and R acting while held; the pair read as a step
    (F, "wire act_p = sh_go && sh == 2'b01;", "wire act_p = sh == 2'b01;"),
    (F, "wire act_r = sh_go && sh == 2'b11;", "wire act_r = 1'b0;"),
    # SELECT + L + R's way back: none (as before 2026-12-28); always the top screen; out of Mark Points too
    (F, "else if (act_r) layout <= layout != 2'd0 || setup ? 2'd0 : one_bot ? 2'd2 : 2'd1;", "else if (act_r) layout <= 2'd0;"),
    (F, "else if (act_r) layout <= layout != 2'd0 || setup ? 2'd0 : one_bot ? 2'd2 : 2'd1;", "else if (act_r) layout <= layout != 2'd0 || setup ? 2'd0 : 2'd1;"),
    (F, "else if (act_r) layout <= layout != 2'd0 || setup ? 2'd0 : one_bot ? 2'd2 : 2'd1;", "else if (act_r) layout <= layout != 2'd0 ? 2'd0 : one_bot ? 2'd2 : 2'd1;"),
    (F, "sh <= reset || !sh_held ? 2'd0 : sh | combos[1:0];", "sh <= reset || !sh_held ? 2'd0 : combos[1:0];"),
    # Picture in Picture (the buttons in full: pip_ctl_test.py): no swap; no hide; Left and Right crossed; the transparency
    # wrapping; steps while hidden; a step in Focused Screen
    (F, "if (act_r) pip_hid <= !pip_hid;\n                else if (act_n || act_p) focus_bot <= !focus_bot;", "if (act_r) pip_hid <= !pip_hid;"),
    (F, "if (act_r) pip_hid <= !pip_hid;\n                else if", "if"),
    (F, "7'b1000_010: pip_move = 3'd1", "7'b1000_010: pip_move = 3'd0"),
    (F, "pip_alpha[2] ? 3'd0", "pip_alpha[2] ? 3'd4"),
    (F, ".dpad_combo_enable(pip_on && !pip_hid && !combo_sel[0])", ".dpad_combo_enable(pip_on && !combo_sel[0])"),
    (F, "wire two_on = pip_on || focus_on;", "wire two_on = pip_on;"),
    # Ignore Screen Rotation for the D-pad or the right stick.
    ('rtl/pocket/nds_controls.sv', "wire rotate_left = rotation == 2'd1 && !setup, rotate_right = rotation == 2'd2 && !setup;",
     "wire rotate_left = 1'b0, rotate_right = 1'b0;"),
    ('rtl/pocket/nds_controls.sv', "|apf_joy[2:0], cursor_stick, apf_joy[15:11]",
     "|apf_joy[2:0], {ry_in, rx_in}, apf_joy[15:11]"),
    # Close Lid written into Mark Points' bit
    ('sim/pocket_ds/tb_settings.sv', "set_a[SET_CLOSE_LID_BIT +: SET_CLOSE_LID_W]", "set_a[SET_SETUP_POINTS_BIT +: SET_CLOSE_LID_W]"),
]


def run(d):
    obj = d / 'obj'
    cmd = [str(TOOLS / 'verilator'), '--binary', '--timing', '-j', '6', '-Wno-fatal', '-Wno-WIDTHEXPAND', '-Wno-WIDTHTRUNC',
           '--top-module', 'tb_settings', *os.environ.get('DEFS', '').split(), '-I' + str(ROOT / 'rtl/pocket'), '--Mdir', str(obj),
           *[str(d / s) for s in SRCS]]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode:
        return 'build failed: ' + (r.stdout + r.stderr)[-800:]
    r = subprocess.run([str(obj / 'Vtb_settings')], capture_output=True, text=True)
    return 'PASS' if 'TEST PASSED' in r.stdout else 'FAIL: ' + r.stdout.strip().splitlines()[0]


def tree(name):
    d = ROOT / 'build/settings' / name
    shutil.rmtree(d, ignore_errors=True)
    for s in SRCS:
        (d / s).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / s, d / s)
    return d


def main():
    r = subprocess.run([sys.executable, str(ROOT / 'tools/ds/settings.py'), '--check',
                        str(ROOT / 'rtl/pocket/nds_settings.svh')])
    if r.returncode:
        sys.exit(1)
    res = run(tree('ref'))
    print('reference:', res)
    if res != 'PASS' or os.environ.get('REF_ONLY'):     # (REF_ONLY=1: no planted bugs; DEFS: more Verilator arguments)
        sys.exit(res != 'PASS')
    missed = 0
    for f, old, new in MUTANTS:                     # (before the long part: each still names one place)
        assert (ROOT / f).read_text().count(old) == 1, old
    first = int(sys.argv[1]) if len(sys.argv) > 1 else 0    # (settings_test.py N: from planted bug N on)
    for i, (f, old, new) in enumerate(MUTANTS):
        if i < first: continue
        d = tree(f'mut{i}')
        s = (d / f).read_text()
        assert s.count(old) == 1, old
        (d / f).write_text(s.replace(old, new))
        res = run(d)
        shutil.rmtree(d, ignore_errors=True)        # (200 MB each)
        caught = res.startswith('FAIL')
        missed += not caught
        print(f'{i} {"caught" if caught else "MISSED"} [{new[:60]}] {res[:80]}', flush=True)
    print(f'{len(MUTANTS) - first - missed} of {len(MUTANTS) - first} caught')
    sys.exit(1 if missed else 0)


if __name__ == '__main__':
    main()
