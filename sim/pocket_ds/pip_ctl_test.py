#!/usr/bin/env python3
"""Picture in Picture's buttons (tb_pip_ctl.sv), then planted bugs it must catch.   sim/pocket_ds/pip_ctl_test.py"""
from pathlib import Path
import subprocess, sys
ROOT = Path(__file__).resolve().parents[2]
MUT = [("wire dp_go = |dpc && !dpc_q;", "wire dp_go = |dpc;"), ("pip_on && !pip_hid && !combo_sel[0]", "pip_on && !combo_sel[0]"),
       ("pip_on && !pip_hid && !combo_sel[0]", "pip_on && !pip_hid"), ("pip_on && !pip_hid && !combo_sel[0]", "!pip_hid && !combo_sel[0]"),
       # the transparency: ends at 100%, round a step early, back instead of on; START acting at once, or on a soft reset too
       ("pip_alpha[2] ? 3'd0 : pip_alpha + 1'b1", "pip_alpha[2] ? 3'd4 : pip_alpha + 1'b1"), ("pip_alpha[2] ? 3'd0", "&pip_alpha[1:0] ? 3'd0"), ("3'd0 : pip_alpha + 1'b1", "3'd0 : pip_alpha - 1'b1"),
       ("stc_q && !stc && !buttons[START]", "stc && !stc_q"), ("stc_q && !stc && !buttons[START]", "stc_q && !stc"),
       ("act_r || dp_go || st_go || set_new", "act_r || st_go || set_new"), ("(two_on ? !focus_bot && pip_hid", "(two_on ? pip_hid"),
       # one place wrong for each way, the middle not crossed, a step past the edge
       ("7'b???1_001: pip_move = 3'd5", "7'b???1_001: pip_move = 3'd1"), ("7'b??10_110: pip_move = 3'd7", "7'b??10_110: pip_move = 3'd0"), ("7'b?100_111: pip_move = 3'd3", "7'b?100_111: pip_move = 3'd7"),
       ("7'b1000_010: pip_move = 3'd1", "7'b1000_010: pip_move = 3'd0"), ("default: pip_move = p;", "default: pip_move = p + 1'b1;"),
       # the swap by one shoulder only or not at all, the hide, a place reset by hiding
       ("else if (act_n || act_p) focus_bot <= !focus_bot;\n                if (dp_go)", "else if (act_n) focus_bot <= !focus_bot;\n                if (dp_go)"),
       ("else if (act_n || act_p) focus_bot <= !focus_bot;\n                if (dp_go)", "else if (act_p) focus_bot <= !focus_bot;\n                if (dp_go)"),
       ("if (act_r) pip_hid <= !pip_hid;", "if (act_r) pip_hid <= pip_hid;"), ("if (act_r) pip_hid <= !pip_hid;", "if (act_r) begin pip_hid <= !pip_hid; pip_pos <= 0; end"),
       ("assign pip_show = !pip_hid;", "assign pip_show = 1'b1;"),
       # Focused Screen: left out of the pair; L + R the top one large as before; touch kept on, or the bottom screen not brought or taken away again
       ("wire two_on = pip_on || focus_on;", "wire two_on = pip_on;"), ("if (act_r) pip_hid <= !pip_hid;", "if (act_r) begin if (pip_on) pip_hid <= !pip_hid; else focus_bot <= 0; end"),
       ("(two_on ? !focus_bot && pip_hid", "(pip_on ? !focus_bot && pip_hid"), ("if (two_on) pip_hid <= 0; else", "if (pip_on) pip_hid <= 0; else"), ("back_hid <= two_on;", "back_hid <= pip_on;"),
       ("pip_on && !pip_hid && !combo_sel[0]", "two_on && !pip_hid && !combo_sel[0]"),
       # 100% taken as hidden
       ("assign pip_show = !pip_hid;", "assign pip_show = !pip_hid && !pip_alpha[2];"),
       # the start, bottom center (the maintainer 2026-12-22): back at bottom right
       ("pip_pos <= 3'd1; pip_alpha <= 0;", "pip_pos <= 3'd0; pip_alpha <= 0;")]
D = ROOT / 'build/pip_ctl'; good = (ROOT / 'rtl/pocket/nds_controls.sv').read_text(); pad = (ROOT / 'rtl/pocket/psx_pocket_pad_combo.sv').read_text()
# ... in the pad: the soft reset kept from the game, by one shoulder let through; START given to the game when SELECT comes up first; a tap of SELECT after it
PAD = [("keys_cpu[L1]&keys_cpu[R1]", "1'b0"), ("keys_cpu[L1]&keys_cpu[R1]", "(keys_cpu[L1]|keys_cpu[R1])"), ("(st_held|start_kept);\n            keys", "1'b0;\n            keys"), ("|(start&st_en)|y_combo;", "|y_combo;"),
       ("start_pass=start&(!st_en|", "start_pass=start&(1'b1|"),
       # held from before SELECT: taken from the game; a combo all the same; for good, also when pressed anew; at once, not from a DS frame on
       ("(!held_back[3]|early[3])", "!held_back[3]"), ("{4{!dpad_held}}|early_d", "{4{!dpad_held}}"), ("wire [5:0] keys_c=keys&~early;", "wire [5:0] keys_c=keys;"), ("dpad_c=keys_cpu[3:0]&~early_d;", "dpad_c=keys_cpu[3:0];"),
       ("early_f<=keys_cpu[Y:A]&(early_f|", "early_f<=(keys_cpu[Y:A]|early_f)&(early_f|"), ("early_d<=keys_cpu[3:0]&(early_d|", "early_d<=(keys_cpu[3:0]|early_d)&(early_d|"),
       ("early_f|{4{!select&tick}}", "early_f|{4{!select}}"), ("early_f|{4{!select&tick}}", "{4{!select&tick}}"), ("early_d|{4{!select&tick}}", "{4{!select&tick}}"), ("early_f|{4{!select&tick}}", "early_f|{4{tick}}"), ("early_d|{4{!select&tick}}", "early_d|{4{tick}}")]


def run(src, n, p=pad):
    d = D / n; d.mkdir(parents=True, exist_ok=True); (d / 'c.sv').write_text(src); (d / 'p.sv').write_text(p)
    r = subprocess.run([str(ROOT / 'tools/verilator-locked'), '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '4', '--top-module', 'tb_pip_ctl', '--Mdir', str(d / 'obj'),
                        *[str(ROOT / f) for f in ('rtl/pocket/nds_cdc.sv', 'sim/pocket_ds/tb_pip_ctl.sv')], str(d / 'p.sv'), str(d / 'c.sv')], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-2500:])
    o = subprocess.run([str(d / 'obj/Vtb_pip_ctl')], capture_output=True, text=True, timeout=600).stdout; subprocess.run(['rm', '-rf', str(d)]); return o     # (160 MB each)


o = run(good, 'good'); print(o[:1500]); bad = 'PIPCTL PASS' not in o; n = 0
for i, (a, b) in enumerate(MUT if not bad else []):
    assert good.count(a) == 1, a
    ok = 'PIPCTL FAIL' in run(good.replace(a, b), f'm{i}'); bad |= not ok; n += ok; print(('caught: ' if ok else 'MISSED: ') + b, flush=True)
for i, (a, b) in enumerate(PAD if 'PIPCTL PASS' in o else []):
    assert pad.count(a) == 1, a
    ok = 'PIPCTL FAIL' in run(good, f'p{i}', pad.replace(a, b)); bad |= not ok; n += ok; print(('caught: ' if ok else 'MISSED: ') + 'pad: ' + b[:60], flush=True)
print(f'{n} of {len(MUT) + len(PAD)} caught')
subprocess.run(['rm', '-rf', str(D)]); sys.exit(bad)
