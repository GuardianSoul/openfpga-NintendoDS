#!/usr/bin/env python3
"""Fast Forward's shortcut in nds_controls (tb_ff_ctl.sv), against the version at REF with the setting Off, then planted bugs.

    sim/pocket_ds/ff_ctl_test.py [REF]          (default 99d042b3a, before Fast Forward; B, X and Y left out under SELECT)
"""
import os, shutil, subprocess, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
REF = next(iter(sys.argv[1:]), '99d042b3a')
C, P = 'rtl/pocket/nds_controls.sv', 'rtl/pocket/psx_pocket_pad_combo.sv'
MUT = [('+define+CTL_FF_MUT', None, None, None),                              # the switch works while the setting is Off
       (None, P, "&modifier&!face_d[3]|y_kept", "&modifier|y_kept"),          # Y held from before SELECT switches it
       (None, P, "&!face_d[3]|y_kept)", "&!face_d[3]|y_kept&modifier)"),      # Hold ends with SELECT
       (None, P, "wire st_en=dpad_combo_enable;", "wire st_en=dpad_combo_enable|y_combo_enable;"),     # START a combo with it, as before
       (None, P, "(!held_back[2]|early[2])&!y_combo;", "(!held_back[2]|early[2]);"),              # the game sees Y
       (None, P, "||(keys_cpu[Y:A]&~face_d))", ")"),                # SELECT + X waits for the hold window
       (None, P, "&~face_d))&!combo_key;", "&~face_d));"),                    # SELECT + Y lets SELECT through
       (None, C, "wire c_touch = combos[3];", "wire c_touch = combos[3] || yc;")]      # Y still the touch mode's too
SAME = [("else if (act_r) layout <= 2'd0;", "else if (act_r) layout <= layout != 2'd0 || setup ? 2'd0 : one_bot ? 2'd2 : 2'd1;"),
        ("    wire set_start = io_we1 && io_wd[14];", "    reg one_bot = 0; always @(posedge clk) if (reset) one_bot <= 0; else if (layout != 2'd0) one_bot <= layout[1];\n    wire set_start = io_we1 && io_wd[14];")]
D = ROOT / 'build/ff_ctl'


def run(tag, define=None, file=None, a=None, b=None):
    d = D / tag; shutil.rmtree(d, ignore_errors=True); d.mkdir(parents=True); src = []
    for f in (C, P):
        o = subprocess.run(['git', 'show', f'{REF}:{f}'], cwd=ROOT, capture_output=True, text=True, check=True).stdout
        n = (ROOT / f).read_text()
        for x, y in (SAME if f == C else ()):           # (SELECT + L + R's way back, 2026-12-28: in both)
            assert o.count(x) == 1, x
            o = o.replace(x, y)
        if f == file:
            assert n.count(a) == 1, a
            n = n.replace(a, b)
        o = o.replace('module nds_controls', 'module old_nds_controls').replace('module psx_pocket_pad', 'module old_psx_pocket_pad').replace('    psx_pocket_pad pad', '    old_psx_pocket_pad pad')
        for k, s in (('old', o), ('new', n)):
            (d / f'{k}_{Path(f).name}').write_text(s); src.append(str(d / f'{k}_{Path(f).name}'))
    r = subprocess.run(['verilator', '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '8', '-O3', '-CFLAGS', '-O2', '--top-module', 'tb_ff_ctl', '--Mdir', str(d / 'obj'),
                        *([define] if define else []), str(ROOT / 'sim/pocket_ds/tb_ff_ctl.sv'), str(ROOT / 'rtl/pocket/nds_cdc.sv'), *src], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-3000:])
    o = subprocess.run([str(d / 'obj/Vtb_ff_ctl')], capture_output=True, text=True).stdout; shutil.rmtree(d); return o.split('- /home')[0]


o = run('good'); print(o, flush=True); bad = 'FFCTL PASS' not in o
if not bad:
    for i, m in enumerate(MUT):
        o = run(f'mut{i}', *m); ok = 'FFCTL FAIL' in o; bad |= not ok
        print(('caught: ' if ok else 'MISSED: ') + (m[0] or m[2]) + '  [' + next((l for l in o.splitlines() if 'ERROR' in l), '')[:120] + ']', flush=True)
sys.exit(bad)
