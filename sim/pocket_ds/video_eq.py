#!/usr/bin/env python3
"""nds_video against its version at REF (default 4fc229a7e, before the shared clock counter): tb_video_eq.sv, every output
equal on every clock; then the same with planted bugs, which must fail.

    sim/pocket_ds/video_eq.py [REF] [--no-mutants] [--only=TEXT] [-GVID2X=1 -GS21=1 -GSTK_FLIP=1 [-GSAME=1 [-GNOLT=1 | -GNOLB=1]] [-GNOPIP=1]]
    (against a REF before Picture in Picture's canvas, 2026-12-21: -GNOPIP=1; pip_test.py checks the canvas)

-G sets tb_video_eq's parameters (docs/results/stacked-layout): the new side's VID2X, S21 and STK_FLIP; their own mutants
run too (MUT_NEW, the ones that should change the other layouts' output with those on).
"""
from pathlib import Path
import os, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]
REF = next((a for a in sys.argv[1:] if not a.startswith('-')), '4fc229a7e')
GP = [a for a in sys.argv[1:] if a.startswith('-G')]
SEED = next((a for a in sys.argv[1:] if a.startswith('+verilator+seed+')), '')     # (two short runs side by side: -GFRAMES=80, and -GFRAMES=81 with a seed)
MUT = [("13'd1051 : 13'd1399", "13'd1051 : 13'd1400"),
       ("t == 13'd2129", "t == 13'd2128"),
       ("gap_l ? 11'd4 : 11'd60", "gap_l ? 11'd5 : 11'd60"),
       ("if (t_last || (line_start && !obuf))", "if (t_last || line_start)"),
       ("fa ? 8'd194 :", "fa ? 8'd193 :"),
       ("f_line <= 8'hFF;", "f_line <= 8'h00;"),
       ("d[0] ^ fl_any", "d[0]"),
       ("(dbl_l ? 3'd2 : 3'd1)", "3'd1"),
       ("ld || vs_k ? 11'd4 : 11'd0", "vs_k ? 11'd4 : 11'd0"),
       ("wire black = (lead_line || pad_line) && !h;", "wire black = lead_line || pad_line;"),
       ("ax5 = nx && dx[3:0] >= 4'd1", "ax5 = nx && dx[3:0] >= 4'd0"),
       ("ny && dy[3:0] <= 4'd12", "ny && dy[3:0] <= 4'd11"),
       ("buf1 <= obuf || ov_px || fl_any", "buf1 <= obuf || ov_px"),
       ("always @(posedge clk) swap_r <= swap;", "always @(posedge clk) if (px_valid) swap_r <= swap;")]      # the bit a pixel too late
# with -GVID2X=1 -GS21=1 -GSTK_FLIP=1: the new parts leaking into the other layouts
MUT_NEW = [("wire ph = VID2X ? ph2 && vt_s :", "wire ph = VID2X ? ph2 && !vt_s :"),           # the other phase
           ("begin hs <= 1'b0; vs <= 1'b0; skip <= 1'b1; end", "begin hs <= 1'b0; skip <= 1'b1; end"),   # VS on the skipped edge too
           ("vs <= 1'b0; skip <= 1'b1; end", "vs <= 1'b0; skip <= 1'b0; end"),             # the repeated pixel not skipped
           # (equivalent here, so not used: !ph or !fast1 dropped from that if, as the `if (ph || (fast1 && ph2))` after
           # it wins on those edges; ph2 dropped, a change between two clk_vid samples: tb_ds_pocket's phase check)
           ("9'd246 : 9'd227) && !(S21 && s21b_l);", "9'd246 : 9'd227) && !S21;"),
           ("wire fast = VID2X && S21 && s21_l && (obuf", "wire fast = VID2X && S21 && (obuf"),
           ("(STK_FLIP && sflip_g) || (bot_px ^ big_b)", "STK_FLIP || (bot_px ^ big_b)"),       # both screens always written
           ("BUF_W[16] ^ w_scr", "BUF_W[16] ^ !w_scr")]
# with -GSAME=1 (the old side the same parameters, a REF that has them): STK_FLIP's copy of the top screen from the live RAM
MUT_SAME = [("S21 && s21b_l ? 13'd1543", "S21 ? 13'd1543"),                           # the stacked short lines 1,544 too
            ("s21_l && (obuf || (lt_lead && !h))", "(s21_l && obuf || dl == 2 && !h)"),  # Large Top's fast lead line in every layout
            ("&& !(pad_now && !pad_s)", "&& !(pad_now && pad_s)"),                     # the even-interval pad gate inverted
            ("if (w_rd_d) w_hold", "if (w_rd) w_hold"),                                 # the even pixel held a clock early
            ("{w_line[1:0], wi, !w_rd}", "{w_line[1:0], wi, w_rd}"),                      # the pair's order
            ("wsel && !(STK_FLIP && sflip_g && !px_scr && !ff_w)", "wsel")]                        # the top screen into the stage too
# with -GFF=1: Fast Forward built in and off
MUT_FF = [("wire wsel = FF && ff_g ?", "wire wsel = FF ?"),                                  # its store gates the pictures while it is off
          ("ff_r ? rpar :", "FF ? rpar :")]                                                  # its buffer is read
os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
D = ROOT / ('build/video_eq' + ''.join(g.replace('-G', '_').replace('=', '') for g in GP))


def run(src):
    D.mkdir(parents=True, exist_ok=True)
    old = subprocess.run(['git', 'show', REF + ':rtl/pocket/nds_video.sv'], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    (D / 'old.sv').write_text(old.replace('module nds_video', 'module old_nds_video'))
    (D / 'new.sv').write_text(src)
    r = subprocess.run(['verilator', '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '8', '-O3', '--top-module', 'tb_video_eq',
                        '-CFLAGS', '-O2 -march=native', '--Mdir', str(D / 'obj'), *GP, *(['+define+VEQ_SAME'] if '-GSAME=1' in GP else []), *(['+define+VEQ_POS'] if '[2:0] pos,' in old else []), *(['+define+VEQ_SWQ'] if 'swap_r' not in old else []), str(ROOT / 'sim/pocket_ds/tb_video_eq.sv'), str(D / 'old.sv'), str(D / 'new.sv')], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-3000:])
    return subprocess.run([str(D / 'obj/Vtb_video_eq'), *([SEED] if SEED else [])], capture_output=True, text=True).stdout


good = (ROOT / 'rtl/pocket/nds_video.sv').read_text()
out = run(good); print(out, flush=True); bad = 'VIDEO PASS' not in out
if not bad and '--no-mutants' not in sys.argv:
    ONLY = next((a.split('=', 1)[1] for a in sys.argv[1:] if a.startswith('--only=')), '')   # (just the mutants whose text has it)
    for a, b in MUT + (MUT_NEW if any(g.endswith('=1') for g in GP) else []) + (MUT_SAME if '-GSAME=1' in GP else []) + (MUT_FF if '-GFF=1' in GP else []):
        if ONLY not in a: continue
        assert good.count(a) == 1, a
        o = run(good.replace(a, b)); ok = 'VIDEO FAIL' in o; bad |= not ok
        print(('caught: ' if ok else 'MISSED: ') + a + '  [' + next((l for l in o.splitlines() if 'ERROR' in l), '')[:80] + ']', flush=True)
subprocess.run(['rm', '-rf', str(D)])
sys.exit(bad)
