#!/usr/bin/env python3
"""nds_video's new layouts (docs/results/stacked-layout): tb_video_layout.sv must pass on the tree's
rtl/pocket/nds_video.sv, then fail on each planted bug below.

    sim/pocket_ds/video_layout.py [--no-mutants] [--dump DIR] [+ph=N] [+slow]   (+ph: clk_vid's phase 0..3; +slow: gpu2d's pace)
"""
from pathlib import Path
import os, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]
MUT = [("{~d[7], d[6:1]}", "{d[7], d[6:1]}"),                                       # the small screen not centered
       ("k <= S21 && s21b_l ? 8'hFE : 8'd0", "k <= S21 && s21b_l ? 8'hFF : 8'd0"),   # Large Bottom without its pad line
       ("(s21_l && d[8] == d[7])", "(s21_l && d[8])"),                               # the left border not black
       ("STK_FLIP && sflip_l ? 8'hFF : 8'd1", "STK_FLIP && sflip_l ? 8'd1 : 8'd1"),  # turned over: the top screen's order
       ("vcount == 9'd194 ? 8'd130", "vcount == 9'd194 ? 8'd129"),                   # turned over: its first line
       ("w_scr <= STK_FLIP && w_nscr", "w_scr <= 1'b0"),                             # the waiting screen to the wrong buffer
       ("if (w_rd_d) w_hold", "if (w_rd) w_hold"),                                   # live copy: the even pixel held a clock early
       ("{w_line[1:0], wi, !w_rd}", "{w_line[1:0], wi, w_rd}"),                        # live copy: the pixel pair's order
       ("wsel && !(STK_FLIP && sflip_g && !px_scr)", "wsel"),                          # the top screen into the stage too
       ("S21 && s21_l && !one ? 3'd3", "S21 && s21_l && !one ? 3'd5"),               # the 2:1 slot
       ("if (big21[0] && layout_in == 0 && rotation == 0) dbl_g <= 1'b1;", ""),      # the large screen not doubled
       ("live_eng = gen_layout == 2'd2 || big_b", "live_eng = gen_layout == 2'd2"),  # Large Bottom shows the top screen large
       ("S21 && s21b_l ? 13'd1543", "S21 && s21_l ? 13'd1543"),                     # Large Top's short lines 1,544 again: its tail at VS
       ("(lead_line && !(lt_lead && h))", "lead_line"),                               # Large Top: DS line 2's second half's HS back (579 HS)
       ("(s21_l && (obuf || (lt_lead && !h)))", "(s21_l && obuf)"),                       # Large Top: VS and the lead line slow again
       ("dbl_l ? d[10:9] == 2'd0 :", "dbl_l ? !d[9] :"),                              # the fast lead half line's DE again at its end
       ("wire top_l = new_px_line ? swap : sw_held;", "wire top_l = top_a;"),
       ("(obuf || pic_line || black) && !(pad_now && !pad_s)", "(obuf || pic_line || black)"),   # every pad out: switches odd (963)
       ("wire ld = lead_line && !h && !obuf;", "wire ld = lead_line && !h;"),        # the lead VS inside Large Bottom's last short line
       ("if (t_first) pad_q <= dpar;", "if (t_first) pad_q <= 1'b1;")]               # (the same, by the latch)           # the game's screen swap taken per frame, not per line
os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
D = ROOT / 'build/video_layout'
DUMP = next((a.split('=', 1)[1] for a in sys.argv[1:] if a.startswith('--dump=')), '')


def run(src):
    D.mkdir(parents=True, exist_ok=True)
    (D / 'new.sv').write_text(src)
    r = subprocess.run(['verilator', '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '8', '-O3', '--top-module', 'tb_video_layout', '-GFRAMES=70',
                        '--Mdir', str(D / 'obj'), str(ROOT / 'sim/pocket_ds/tb_video_layout.sv'), str(D / 'new.sv')], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-3000:])
    # (the switches: Large Top <-> Large Bottom both ways, rotated right <-> both, Large Bottom <-> stacked; +seq= overrides)
    seq = [] if any(a.startswith('+seq=') for a in sys.argv[1:]) else ['+seq=0102013120']
    return subprocess.run([str(D / 'obj/Vtb_video_layout')] + seq + (['+dump=' + DUMP] if DUMP else []) + [a for a in sys.argv[1:] if a.startswith('+')],
                          capture_output=True, text=True).stdout


good = (ROOT / 'rtl/pocket/nds_video.sv').read_text()
out = run(good); print(next((l for l in out.splitlines() if 'LAYOUT' in l), out[-500:]), flush=True); bad = 'LAYOUT PASS' not in out
DUMP = ''
if not bad and '--no-mutants' not in sys.argv:
    for a, b in MUT:
        assert good.count(a) == 1, a
        o = run(good.replace(a, b)); ok = 'LAYOUT FAIL' in o; bad |= not ok
        print(('caught: ' if ok else 'MISSED: ') + a + '  [' + next((l for l in o.splitlines() if 'LAYOUT' in l), '')[:150] + ']', flush=True)
subprocess.run(['rm', '-rf', str(D)])
sys.exit(bad)
