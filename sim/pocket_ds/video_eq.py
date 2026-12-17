#!/usr/bin/env python3
"""nds_video against its version at REF (default 4fc229a7e, before the shared clock counter): tb_video_eq.sv, every output
equal on every clock; then the same with planted bugs, which must fail.

    sim/pocket_ds/video_eq.py [REF] [--no-mutants]
"""
from pathlib import Path
import os, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]
REF = next((a for a in sys.argv[1:] if not a.startswith('-')), '4fc229a7e')
MUT = [("13'd1051 : 13'd1399", "13'd1051 : 13'd1400"),
       ("t == 13'd2129", "t == 13'd2128"),
       ("gap_l ? 11'd4 : 11'd60", "gap_l ? 11'd5 : 11'd60"),
       ("if (t_last || (line_start && !obuf))", "if (t_last || line_start)"),
       ("pip_g[1] ? 9'h13F : 9'h1FF", "pip_g[1] ? 9'h13E : 9'h1FF"),
       ("(flip_l ? 8'd194 : 8'd1)", "(flip_l ? 8'd193 : 8'd1)"),
       ("f_line <= 8'hFF;", "f_line <= 8'h00;"),
       ("d[0] ^ flip_l", "d[0]"),
       ("(dbl_l ? 3'd2 : 3'd1)", "3'd1"),
       ("(lead_line && !h ? 11'd4 : 11'd0)", "11'd0"),
       ("wire black = (lead_line || pad_line) && !h;", "wire black = lead_line || pad_line;"),
       ("ax5 = nx && dx[3:0] >= 4'd1", "ax5 = nx && dx[3:0] >= 4'd0"),
       ("ny && dy[3:0] <= 4'd12", "ny && dy[3:0] <= 4'd11"),
       ("buf1 <= obuf || ov_px || flip_l", "buf1 <= obuf || ov_px")]
os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
D = ROOT / 'build/video_eq'


def run(src):
    D.mkdir(parents=True, exist_ok=True)
    old = subprocess.run(['git', 'show', REF + ':rtl/pocket/nds_video.sv'], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    (D / 'old.sv').write_text(old.replace('module nds_video', 'module old_nds_video'))
    (D / 'new.sv').write_text(src)
    r = subprocess.run(['verilator', '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '4', '-O3', '--top-module', 'tb_video_eq',
                        '--Mdir', str(D / 'obj'), str(ROOT / 'sim/pocket_ds/tb_video_eq.sv'), str(D / 'old.sv'), str(D / 'new.sv')], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-3000:])
    return subprocess.run([str(D / 'obj/Vtb_video_eq')], capture_output=True, text=True).stdout


good = (ROOT / 'rtl/pocket/nds_video.sv').read_text()
out = run(good); print(out, flush=True); bad = 'VIDEO PASS' not in out
if not bad and '--no-mutants' not in sys.argv:
    for a, b in MUT:
        assert good.count(a) == 1, a
        o = run(good.replace(a, b)); ok = 'VIDEO FAIL' in o; bad |= not ok
        print(('caught: ' if ok else 'MISSED: ') + a + '  [' + next((l for l in o.splitlines() if 'ERROR' in l), '')[:80] + ']', flush=True)
subprocess.run(['rm', '-rf', str(D)])
sys.exit(bad)
