#!/usr/bin/env python3
"""Picture in Picture's wiring in core_top_ds.sv, which tb_pip and tb_pip_ctl don't compile: Screen Mode's decode and the
nds_video instance, cut out of the file and run against a table for every Screen Mode, large screen, place, transparency,
Fill and Mark Points state (iverilog). Then planted bugs it must catch.   sim/pocket_ds/pip_top_test.py"""
from pathlib import Path
import os, re, subprocess, sys, tempfile
ROOT = Path(__file__).resolve().parents[2]
B = Path(os.environ.get('TOOLS', Path.cwd() / 'build/tools/oss-cad-suite/bin'))
src = (ROOT / 'rtl/pocket/core_top_ds.sv').read_text(); svh = (ROOT / 'rtl/pocket/nds_settings.svh').read_text()
dec = src[src.index('    wire [2:0] screen_mode = '):]; dec = dec[:dec.index('    wire tp_setup, tp_card;')]
inst = src[src.index('    nds_video #('):]; inst = inst[:inst.index(';') + 1] if ';' not in inst.split('.skip(s_skip));')[0] else inst.split('.skip(s_skip));')[0] + '.skip(s_skip));'
MUT = [("the large screen's swap ignored", "(focus_bot ? 2'd2 : 2'd1)", "2'd1"), ("the screens crossed", "(focus_bot ? 2'd2 : 2'd1)", "(focus_bot ? 2'd1 : 2'd2)"),
       ("a saved PiP: Top Screen lost", "screen_mode == 3'd2 || screen_mode == 3'd3", "screen_mode == 3'd2"),
       ("hidden: the plain single screen (slot 1)", ".dbl_in(pip_on || foc_one || tp_setup)", ".dbl_in(pip_on && pip_show || foc_one || tp_setup)"),
       ("small screen always on", "pip_on && pip_show && !pip_alpha[2])", "pip_on && !pip_alpha[2])"),
       ("100%: the small screen opaque", "pip_on && pip_show && !pip_alpha[2])", "pip_on && pip_show)"), ("100%: the large screen centered", ".pos(tp_setup || !pip_show ? 3'd3 : pip_pos)", ".pos(tp_setup || !pip_show || pip_alpha[2] ? 3'd3 : pip_pos)"),
       ("100%: the marks gone too", ".pip(tp_setup ? tp_card : pip_on && pip_show && !pip_alpha[2])", ".pip((tp_setup ? tp_card : pip_on && pip_show) && !pip_alpha[2])"),
       ("the marks always on", ".pip(tp_setup ? tp_card :", ".pip(tp_setup ? 1'b1 :"), ("place fixed", ".pos(tp_setup || !pip_show ? 3'd3 : pip_pos)", ".pos(3'd3)"), ("hidden: not centered", ".pos(tp_setup || !pip_show ? 3'd3 : pip_pos)", ".pos(tp_setup ? 3'd3 : pip_pos)"),
       ("the marks at the small screen's place", ".pos(tp_setup || !pip_show ? 3'd3 : pip_pos)", ".pos(!pip_show ? 3'd3 : pip_pos)"), ("transparency lost", ".alpha(pip_alpha[1:0])", ".alpha(2'd0)"),
       ("Fill over PiP", "&& !pip_on && !foc_one && !tp_setup), .gap", "&& !foc_one && !tp_setup), .gap"),
       # Focused Screen with the other screen hidden: still both; hidden in every mode; Fill over it; the plain single screen
       ("Focused: nothing hidden", "focus_on && !pip_show;", "1'b0;"), ("the other modes hidden too", "focus_on && !pip_show;", "!pip_show;"),
       ("Fill over Focused's one screen", "&& !foc_one && !tp_setup), .gap", "&& !tp_setup), .gap"), ("Focused: the plain single screen", ".dbl_in(pip_on || foc_one || tp_setup)", ".dbl_in(pip_on || tp_setup)"), ("Mark Points as PiP", ".card(tp_setup)", ".card(tp_card)")]
TB = '''`timescale 1ns/1ps
module nds_video #(parameter VID2X = 0, S21 = 0, STK_FLIP = 0) (input clk, reset, vid_t, input [1:0] big21, layout_in, input [2:0] cur_col, input [1:0] rotation,
    input fill, gap, dbl_in, card, pip, input [2:0] pos, input [1:0] alpha, input touch, pen, input [7:0] cur_x, cur_y, input px_valid, px_eng, input [7:0] px_line, px_x,
    input [17:0] px_rgb, input line_start, input [8:0] vcount, input swap, output frame_pulse, w_req, output [23:0] w_addr, output [31:0] w_data, input w_ack, output w_hot,
    r_req, output [23:0] r_addr, input r_ack, r_rvalid, input [31:0] r_rdata, output [15:0] underruns, output [1:0] layout, output [23:0] rgb, output de, hs, vs, skip); endmodule
module tb;
%s
    localparam VID2X = 1, S21 = 1, STK_FLIP = 1;
    reg [SET_BITS-1:0] set_b; reg tp_setup, tp_card, pip_show, r_big; reg [2:0] pip_pos; reg [2:0] pip_alpha, m3; reg [1:0] layout_sel; reg b, f; reg clk_sys = 0, rst_sys = 0, cursor = 0, pen = 0;
    wire [2:0] cur_col = 0; wire [7:0] pen_x = 0, pen_y = 0, px_line, px_x; wire [17:0] px_rgb; wire [8:0] vcount; wire [23:0] vw_addr, vr_addr, s_rgb; wire [31:0] vw_data, vr_rdata;
    wire [15:0] underruns; wire [1:0] layout; reg vid_t = 0;
%s
    assign focus_bot = r_big;
%s
    integer i, m, bad = 0, n = 0; reg p; reg [1:0] el, er; reg [16:0] w, g;
    initial begin
        for (i = 0; i < (1 << 17); i = i + 1) begin
            {b, f, m3, tp_setup, tp_card, pip_show, r_big, pip_pos, pip_alpha, layout_sel} = i[16:0]; m = m3; set_b = {SET_BITS{b}}; if (pip_alpha[2]) pip_alpha = 4; if (layout_sel == 3) layout_sel = 0;
            set_b[SET_SCREEN_MODE_BIT +: 3] = m; set_b[SET_ASPECT_RATIO_BIT] = f; #1;
            p = m == 2 || m == 3 || m == 6 && !pip_show; er = m == 4 ? 2 : m == 5 ? 1 : 0; el = p ? (r_big ? 2 : 1) : m == 6 ? 0 : layout_sel;
            // {layout, rotation, fill, gap, doubled, marks, small screen, place, transparency, S21}
            w = tp_setup ? {2'd2, 2'd0, 1'b0, m == 1, 1'b1, 1'b1, tp_card, 3'd3, pip_alpha[1:0], r_big, m == 6} : {el, er, f && !p, m == 1, p, 1'b0, p && pip_show && pip_alpha != 4, pip_show ? pip_pos : 3'd3, pip_alpha[1:0], r_big, m == 6};
            g = {video.layout_in, video.rotation, video.fill, video.gap, video.dbl_in, video.card, video.pip, video.pos, video.alpha, video.big21};
            n = n + 1; if (g !== w) begin bad = bad + 1; if (bad < 4) $display("FAIL mode %%0d big %%0d show %%0d setup %%0d: %%b want %%b", m, r_big, pip_show, tp_setup, g, w); end
        end
        $display("%%s: %%0d states, %%0d wrong", bad == 0 ? "PIPTOP PASS" : "PIPTOP FAIL", n, bad); $finish;
    end
endmodule
'''


def run(d, i):
    with tempfile.TemporaryDirectory(dir=ROOT / 'build') as t:
        f = Path(t) / 't.sv'; f.write_text(TB % (svh, d, i))
        r = subprocess.run([str(B / 'iverilog'), '-g2012', '-o', t + '/t.vvp', str(f)], capture_output=True, text=True)
        if r.returncode: sys.exit('build failed: ' + r.stderr[-2000:])
        return subprocess.run([str(B / 'vvp'), t + '/t.vvp'], capture_output=True, text=True).stdout


(ROOT / 'build').mkdir(exist_ok=True); o = run(dec, inst); print(o); bad = 'PIPTOP PASS' not in o; n = 0
for i, (t, a, b) in enumerate(MUT if not bad else []):
    assert (dec + inst).count(a) == 1, a
    o = run(dec.replace(a, b), inst.replace(a, b)); ok = 'PIPTOP FAIL' in o; n += ok; print(f'{i + 1} {"caught" if ok else "MISSED"}: {t} [{o[o.rindex('PIPTOP'):].splitlines()[0]}]', flush=True)
if not bad: print(f'{n} of {len(MUT)} caught')
sys.exit(bad or n != len(MUT))
