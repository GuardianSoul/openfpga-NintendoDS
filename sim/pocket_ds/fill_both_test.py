#!/usr/bin/env python3
"""Fill + Center, Fill + Stretch and Picture in Picture in core_top_ds.sv (FILL3D 2, FILL_PIP, FILL_STR): what the setting, the layout, SELECT's hiding, Mark
Points, Fast Forward and the Dock make of nds_video's and the 3D engine's switches, the expressions cut out of the file, in every state, with the dock notice
(0x00B2) through the real core_bridge_cmd_lean. With both switches off the outputs equal another revision's (default d5ddde635, NDSPlay112). Then planted bugs.
    sim/pocket_ds/fill_both_test.py [REV]     (docs/results/fill-stretch-20261231)"""
from pathlib import Path
import os, re, shutil, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]; REV = sys.argv[1] if len(sys.argv) > 1 else 'd5ddde635'
V = Path(os.environ.get('TOOLS', Path.cwd() / 'build/tools/oss-cad-suite/bin')) / 'verilator'
SVH = (ROOT / 'rtl/pocket/nds_settings.svh').read_text()


def port(src, n):
    call = src[src.index('    nds_video #('):]; i = call.index('.' + n + '(') + len(n) + 2; d, j = 1, i
    while d: d += {'(': 1, ')': -1}.get(call[j], 0); j += 1
    return call[i:j - 1]


def module(name, src, new):
    cut = lambda a, b: src[src.index(a):src.index(b, src.index(a))]
    dec = cut('    wire [2:0] screen_mode = ', '    wire tp_setup, tp_card;')
    gen = cut('    wire fill3d;\n', '    // APF order -> DS order')
    return f'''module {name} #(parameter FILL3D = 2, FILL_PIP = 1, FILL_STR = 1) (input clk_74a, clk_bus, dock_note74, tp_setup, pip_show, ff_on, focus_bot_i, input [1:0] layout_sel, input [2:0] pip_pos,
    input [31:0] cont1_key, input [SET_BITS-1:0] set_b, output [1:0] o_lay, o_rot, output o_fill, o_dbl, o_mid, o_f3, o_f3s, output [2:0] o_pos);
    wire clk_sys = clk_bus; wire [1:0] scr;
{dec}
    assign focus_bot = focus_bot_i;
{gen}
    assign o_lay = {port(src, 'layout_in')}; assign o_rot = {port(src, 'rotation')}; assign o_fill = {port(src, 'fill')}; assign o_dbl = {port(src, 'dbl_in')};
    assign o_pos = {port(src, 'pos')}; assign o_mid = {port(src, 'mid') if new else "1'b0"}; assign o_f3 = fill3d; assign o_f3s = {'fill3d_s' if new else "1'b0"};
endmodule
'''


TB = '''`timescale 1ns/1ps
%s
%s
module tb;
    parameter FILL_PIP = 1, FILL_STR = 1;
    reg clk_74a = 0, clk_bus = 0; always #5 clk_74a = !clk_74a; always #7 clk_bus = !clk_bus;
    reg [SET_BITS-1:0] set_b = 0; reg setup = 0, show = 1, bot = 0, ff = 0; reg [1:0] lay = 0; reg [2:0] pp = 0; reg [31:0] key = 32'h1000_0000; wire note74;
    wire [1:0] al, ar, bl, br; wire af, ad, am, a3, as, bf, bd, bm, b3, bs; wire [2:0] ap, bp;
    new_top #(.FILL_PIP(FILL_PIP), .FILL_STR(FILL_STR)) a (clk_74a, clk_bus, note74, setup, show, ff, bot, lay, pp, key, set_b, al, ar, af, ad, am, a3, as, ap);
    old_top b (clk_74a, clk_bus, note74, setup, show, ff, bot, lay, pp, key, set_b, bl, br, bf, bd, bm, b3, bs, bp);
    reg wr = 0; reg [31:0] ba = 0, bw = 0;
    core_bridge_cmd_lean #(.DOCK(1)) u (.clk(clk_74a), .bridge_endian_little(1'b0), .bridge_addr(ba), .bridge_rd(1'b0), .bridge_wr(wr), .bridge_wr_data(bw),
        .osnotify_docked(note74), .status_boot_done(1'b1), .status_setup_done(1'b1), .status_running(1'b1));
    task w(input [31:0] x, input [31:0] d); begin @(negedge clk_74a); ba = x; bw = d; wr = 1; @(negedge clk_74a); wr = 0; end endtask
    task notice(input d); begin w(32'hF800_0020, d); w(32'hF800_0000, 32'h434D_00B2); repeat (20) @(negedge clk_74a); end endtask
    integer n = 0, bad = 0, diff = 0, nc = 0, ns = 0, d, i; reg dk, pip, foc, rot, on, str, cen; reg [1:0] v; reg [2:0] m;
    initial begin
        for (d = 0; d < 6; d = d + 1) begin                                 // in the hand, notice, taken out, controller types 3 and 0 (none), 1 with the notice
            case (d) 0: notice(0); 1: notice(1); 2: notice(0); 3: key = 32'h3000_0000; 4: key = 0; default: begin key = 32'h1000_0000; notice(1); end endcase
            dk = d == 1 || d == 3 || d == 5;
            for (i = 0; i < 2048; i = i + 1) begin
                {v, m, lay, setup, show, bot, ff} = i[10:0]; pp = i[10:8] ^ i[6:4];
                if (lay != 3) begin                                         // (a 3 saved with Fill + Stretch, without it: as 2, Fill Screen)
                    set_b = 0; set_b[SET_SCREEN_MODE_BIT +: 3] = m; set_b[SET_ASPECT_RATIO_BIT +: 2] = v; repeat (6) @(negedge clk_bus); n = n + 1;
                    // what each picture should be
                    pip = m == 2 || m == 3; foc = m == 6; rot = m == 4 || m == 5;
                    on = v >= 2 && !rot && !setup && (pip ? FILL_PIP != 0 || !show : foc ? !show : lay != 0);
                    str = FILL_STR != 0 && on && v == 3 && !pip && !foc && !dk; cen = on && !str; nc = nc + cen; ns = ns + str;
                    if (a3 !== (str || cen && !ff) || (a3 && as !== str) || am !== (cen && FILL_PIP != 0) || ad !== (cen || pip || foc && !show || setup) ||
                        af !== (v != 0 && !pip && !(foc && !show) && !setup && !cen) || ap !== (setup || !show || cen && !pip ? 3'd3 : pp)) begin
                        bad = bad + 1; if (bad < 4) $display("dock %%0d value %%0d mode %%0d layout %%0d setup %%b small %%b ff %%b: fill3d %%b%%b fill %%b canvas %%b mid %%b pos %%0d", d, v, m, lay, setup, show, ff, a3, as, af, ad, am, ap);
                    end
                    if (FILL_PIP == 0 && FILL_STR == 0 && ({al, ar, af, ad, a3, ap, am} !== {bl, br, bf, bd, b3, bp, 1'b0} || a3 && as)) diff = diff + 1;
                end
            end
        end
        $display("FILLBOTH %%s: %%0d states (%%0d Center, %%0d Stretch), %%0d wrong, %%0d unlike the other revision", bad == 0 && diff == 0 && nc > 100 && (FILL_STR == 0 || ns > 100) ? "PASS" : "FAIL", n, nc, ns, bad, diff); $finish;
    end
endmodule
'''
new = (ROOT / 'rtl/pocket/core_top_ds.sv').read_text()
old = subprocess.run(['git', 'show', REV + ':rtl/pocket/core_top_ds.sv'], cwd=ROOT, capture_output=True, text=True, check=True).stdout


def run(src, pip=1, st=1):
    t = ROOT / 'build/fill_both'; shutil.rmtree(t, ignore_errors=True); t.mkdir(parents=True)
    (t / 't.sv').write_text(SVH + TB % (module('new_top', src, True), module('old_top', old, False)))
    r = subprocess.run([str(V), '--binary', '--timing', '-j', '4', '-Wno-fatal', '-Wno-lint', '-Wno-WIDTH', '-Wno-CASEX', '-Wno-BLKANDNBLK', '-Wno-PINMISSING', f'-GFILL_PIP={pip}', f'-GFILL_STR={st}',
                        '--top-module', 'tb', '--Mdir', str(t / 'o'), str(t / 't.sv'), 'rtl/apf/core_bridge_cmd_lean.v', 'rtl/pocket/nds_cdc.sv', 'rtl/apf/common.v', 'sim/probe/mf_datatable_model.sv'],
                       cwd=ROOT, capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-2500:])
    return subprocess.run([str(t / 'o/Vtb')], capture_output=True, text=True).stdout.strip()


bad = 0
for p in (0, 1):
    for s in (0, 1): o = run(new, p, s); print(f'FILL_PIP {p} FILL_STR {s}:', o, flush=True); bad += 'PASS' not in o
MUT = [('Stretch in the Dock', "&& !dock_b && !pip_on && !focus_on;", "&& !pip_on && !focus_on;"), ('Stretch beside a small screen', "&& !dock_b && !pip_on &&", "&& !dock_b &&"),
       ('Stretch in Focused Screen', "&& !pip_on && !focus_on;", "&& !pip_on;"), ('Stretch loses its lines in Fast Forward', "f_on && (str || !ff_on)", "f_on && !ff_on"),
       ('Center keeps its lines in Fast Forward', "f_on && (str || !ff_on)", "f_on"), ('Stretch on the canvas', "cv230 = f_on && !str;", "cv230 = f_on;"),
       ('the engine draws 230 lines for Stretch', "fills_q <= str;", "fills_q <= 1'b0;"), ('Picture in Picture: the small screen loses its place', "cv230 && !(FILL_PIP != 0 && pip_on) ||", "cv230 ||"),
       ('a saved 3 without Fill + Stretch: nothing filled', "f_on = set_b[SET_ASPECT_RATIO_BIT + 1] &&", "f_on = set_b[SET_ASPECT_RATIO_BIT + 1] && (FILL_STR != 0 || !set_b[SET_ASPECT_RATIO_BIT]) &&", 0),
       ('Picture in Picture: the canvas not told', ".mid(FILL_PIP != 0 && cv230)", ".mid(1'b0)"), ('the controller type not looked at', "dock_note74 || cont1_key[31:29] != 3'd0", "dock_note74")]
for t, a, b, *st in MUT:
    assert a in new, t
    ok = 'FILLBOTH FAIL' in run(new.replace(a, b, 1), st=st[0] if st else 1); bad += not ok; print('caught' if ok else 'MISSED', t, flush=True)
sys.exit(bad != 0)
