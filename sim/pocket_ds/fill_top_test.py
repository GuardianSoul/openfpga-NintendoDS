#!/usr/bin/env python3
"""Fill Screen's wiring in core_top_ds.sv (FILL3D): the scaler's fill and the 3D engine's fill3d, cut out of the file, for every Screen Mode, layout,
setting value and Mark Points state, with the dock notice (0x00B2) sent through the real core_bridge_cmd_lean and with a docked controller's type.
Then planted bugs it must catch.   sim/pocket_ds/fill_top_test.py   (docs/results/fill-screen-20261231)"""
from pathlib import Path
import os, re, shutil, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]
V = Path(os.environ.get('TOOLS', Path.cwd() / 'build/tools/oss-cad-suite/bin')) / 'verilator'
src = (ROOT / 'rtl/pocket/core_top_ds.sv').read_text(); svh = (ROOT / 'rtl/pocket/nds_settings.svh').read_text()
cut = lambda a, b: src[src.index(a):src.index(b, src.index(a))]
dec = cut('    wire [2:0] screen_mode = ', '    wire tp_setup, tp_card;')
gen = cut('    wire fill3d;\n', '    // APF order -> DS order')
fill = re.search(r'\.fill\((.*?)\), \.gap', src)[1]
TB = '''`timescale 1ns/1ps
module tb;
%s
    parameter FILL3D = 1, FILL_PIP = 0, FILL_STR = 0;      // (both on: fill_both_test.py)
    reg clk_74a = 0, clk_bus = 0; always #5 clk_74a = !clk_74a; always #7 clk_bus = !clk_bus; wire clk_sys = clk_bus;
    reg [SET_BITS-1:0] set_b = 0; reg tp_setup = 0, pip_show = 1; reg [1:0] layout_sel = 0; reg [31:0] cont1_key = 32'h1000_0000; reg ff_on = 0;
    wire dock_note74; assign focus_bot = 1'b0;
%s
%s
    wire vfill = %s;
    reg wr = 0; reg [31:0] ba = 0, bw = 0; wire busy_ok;
    core_bridge_cmd_lean #(.DOCK(FILL3D)) u (.clk(clk_74a), .bridge_endian_little(1'b0), .bridge_addr(ba), .bridge_rd(1'b0), .bridge_wr(wr), .bridge_wr_data(bw),
        .osnotify_docked(dock_note74), .status_boot_done(1'b1), .status_setup_done(1'b1), .status_running(1'b1));
    task w(input [31:0] a, input [31:0] d); begin @(negedge clk_74a); ba = a; bw = d; wr = 1; @(negedge clk_74a); wr = 0; end endtask
    task notice(input d); begin w(32'hF800_0020, d); w(32'hF800_0000, 32'h434D_00B2); repeat (20) @(negedge clk_74a); end endtask
    integer bad = 0, n = 0, d, i; reg dk, want3, wantf; reg [1:0] v; reg [2:0] m;
    initial begin
        for (d = 0; d < 6; d = d + 1) begin                                 // in the hand, notice, taken out, controller types 3 and 0 (none), 1 with the notice
            case (d) 0: notice(0); 1: notice(1); 2: notice(0); 3: cont1_key = 32'h3000_0000; 4: cont1_key = 0; default: begin cont1_key = 32'h1000_0000; notice(1); end endcase
            dk = d == 1 || d == 3 || d == 5;
            for (i = 0; i < 256; i = i + 1) begin
                {v, m, layout_sel, tp_setup} = i[7:0]; if (layout_sel == 3) layout_sel = 0; if (v == 3) v = 0;
                set_b = 0; set_b[SET_SCREEN_MODE_BIT +: 3] = m; set_b[SET_ASPECT_RATIO_BIT +: 2] = v;
                ff_on = FILL3D == 2 && d[0]; repeat (6) @(negedge clk_bus);
                // a single screen, upright, no Picture in Picture or Focused Screen, no Mark Points
                want3 = FILL3D != 0 && v == 2 && (FILL3D == 2 ? !ff_on : !dk) && layout_sel != 0 && (m == 0 || m == 1 || m == 7) && !tp_setup;
                wantf = (FILL3D != 0 ? v != 0 : v == 1) && m != 2 && m != 3 && !tp_setup && !(FILL3D == 2 && v == 2 && layout_sel != 0 && (m == 0 || m == 1 || m == 7));   // (230 lines: the canvas as it is, not stretched)
                n = n + 1; if (fill3d !== want3 || vfill !== wantf) begin bad = bad + 1; if (bad < 4) $display("dock state %%0d value %%0d mode %%0d layout %%0d setup %%0d: fill3d %%b want %%b, fill %%b want %%b", d, v, m, layout_sel, tp_setup, fill3d, want3, vfill, wantf); end
            end
        end
        $display("FILLTOP %%s: %%0d states, %%0d wrong", bad == 0 ? "PASS" : "FAIL", n, bad); $finish;
    end
endmodule
'''


def run(g, f, bridge=None, p=1):
    t = ROOT / 'build/fill_top'; shutil.rmtree(t, ignore_errors=True); t.mkdir(parents=True)
    (t / 't.sv').write_text(TB % (svh, dec, g, f)); b = (ROOT / 'rtl/apf/core_bridge_cmd_lean.v').read_text()
    (t / 'b.v').write_text(b if bridge is None else b.replace(*bridge))
    r = subprocess.run([str(V), '--binary', '--timing', '-j', '4', '-Wno-fatal', '-Wno-lint', '-Wno-WIDTH', '-Wno-CASEX', '-Wno-BLKANDNBLK', '-Wno-PINMISSING', f'-GFILL3D={p}', '--top-module', 'tb', '--Mdir', str(t / 'o'),
                        str(t / 't.sv'), str(t / 'b.v'), 'rtl/pocket/nds_cdc.sv', 'rtl/apf/common.v', 'sim/probe/mf_datatable_model.sv'], cwd=ROOT, capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + r.stderr[-1500:])
    return subprocess.run([str(t / 'o/Vtb')], capture_output=True, text=True).stdout.strip()


MUT2 = [('230 lines: both screens too', gen.replace(": layout_sel != 2'd0)", ": 1'b1)"), fill, None), ('230 lines in Fast Forward', gen.replace('f_on && (str || !ff_on)', 'f_on'), fill, None)]
MUT = [('docked: still the taller view', gen.replace('&& !dock_b ', ''), fill, None), ('the controller type not looked at', gen.replace("|| cont1_key[31:29] != 3'd0", ''), fill, None),
       ('both screens: the taller view too', gen.replace("&& layout_sel != 2'd0 ", ''), fill, None), ('Fill Screen not stretched', gen, fill.replace('|| FILL3D != 0 && set_b[SET_ASPECT_RATIO_BIT + 1]', ''), None),
       ('the notice an unknown command', gen, fill, ("if (DOCK) osnotify_docked <= host_20[0];", ''))]
bad = 0
for p in (0, 1, 2):                                      # 2 (230 real lines): the Dock doesn't matter, Fast Forward shows the DS's lines alone
    o = run(gen, fill, p=p); print(f'FILL3D {p}:', o); bad += 'PASS' not in o
for t, g, f, b in MUT:
    assert g != gen or f != fill or b, t
    o = run(g, f, b); ok = 'FILLTOP FAIL' in o; bad += not ok; print('caught' if ok else 'MISSED', t, flush=True)
for t, g, f, b in MUT2:
    assert g != gen, t
    ok = 'FILLTOP FAIL' in run(g, f, b, 2); bad += not ok; print('caught' if ok else 'MISSED', t, flush=True)
sys.exit(bad != 0)
