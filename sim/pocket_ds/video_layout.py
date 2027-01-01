#!/usr/bin/env python3
"""nds_video's new layouts (docs/results/stacked-layout): tb_video_layout.sv must pass on the tree's
rtl/pocket/nds_video.sv without the lead line (NOLEAD, every layout after every other one, held 5 frames and then 6) and with
it (as it was), then fail on each planted bug below.

    sim/pocket_ds/video_layout.py [--no-mutants | --only-mutants] [--only=TEXT] [--dump=DIR] [+seq=MODES] [+ph=N] [+slow]
    (+ph: clk_vid's phase 0..3; +slow: gpu2d's pace)
"""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import os, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]
# (NOLEAD, today's text, the planted bug): 0 for the bugs in the lead line itself
MUT = [
       # without the lead line: the DS's row 0 first, its row 191 last, HS and the pad line
       (1, "((lead_line && !NOLEAD) || pad_line)", "(lead_line || pad_line)"),          # the lead line back: row 0 second
       (1, " && !(NOLEAD && vs_k);", ";"),                                              # ... Large Bottom's
       (1, "(k == 8'd192 || gl != 0)", "(k >= 8'd191 || gl != 0)"),                     # the stacked picture's last row black
       (1, "wire live_line = dl >= 3 && dl <= 194;", "wire live_line = dl >= 3 && dl <= 193;"),   # one screen's last row not sent
       (1, "wire live_line = dl >= 3 &&", "wire live_line = dl >= 4 &&"),               # the first row not sent
       (1, "show || (layout != 0 && !cv_l)", "obuf && !vs_k || show || (layout != 0 && !cv_l)"),         # an HS for the pad line that isn't sent
       (1, "show || (layout != 0 && !cv_l)", "vs_k || show || (layout != 0 && !cv_l)"),   # an HS on Large Bottom's lead line
       (1, "show || (layout != 0 && !cv_l)", "show || layout != 0"),                    # Picture in Picture's canvas: an HS on every line, as before
       (1, "NOLEAD && t_first ? dpar : pad_q", "pad_q"),                                # the pad line's HS by the line before's count (one phase of clk_vid)
       (1, "pc == (ld || vs_k ? 11'd4 : 11'd0)", "pc == (vs_k ? 11'd4 : 11'd0)"),       # one screen: HS on VS's clock
       (1, "(obuf || pic_line || black) && !(pad_now && !pad_s)", "(obuf || pic_line || black)"),   # every pad line out
       (1, "if (t_first) pad_q <= dpar;", "if (t_first) pad_q <= 1'b1;"),               # (the same, by the latch)
       (1, "if (t_first) pad_q <= dpar;", "if (t_first) pad_q <= 1'b0;"),               # never one: an odd interval after Large Bottom
       (1, "{~d[7], d[6:1]}", "{d[7], d[6:1]}"),                                        # the small screen not centered
       (1, "(s21_l && d[8] == d[7])", "(s21_l && d[8])"),                               # the left border not black
       (1, "STK_FLIP && sflip_l ? 8'hFF : 8'd1", "STK_FLIP && sflip_l ? 8'd1 : 8'd1"),  # turned over: the top screen's order
       (1, "vcount == 9'd194 ? 8'd130", "vcount == 9'd194 ? 8'd129"),                   # turned over: its first line
       (1, "w_scr <= (STK_FLIP || FF) && w_nscr", "w_scr <= 1'b0"),                     # the waiting screen to the wrong buffer
       (1, "if (w_rd_d) w_hold", "if (w_rd) w_hold"),                                   # live copy: the even pixel held a clock early
       (1, "{w_line[1:0], wi, !w_rd}", "{w_line[1:0], wi, w_rd}"),                      # live copy: the pixel pair's order
       (1, "wsel && !(STK_FLIP && sflip_g && !px_scr && !ff_w)", "wsel"),               # the top screen into the stage too
       (1, "S21 && s21_l && !one ? 3'd3", "S21 && s21_l && !one ? 3'd5"),               # the 2:1 slot
       (1, "if (big21[0] && layout_in == 0 && rotation == 0) dbl_g <= 1'b1;", ""),      # the large screen not doubled
       (1, "live_eng = gen_layout == 2'd2 || big_b", "live_eng = gen_layout == 2'd2"),  # Large Bottom shows the top screen large
       (1, "S21 && s21b_l ? 13'd1543", "S21 && s21_l ? 13'd1543"),                      # Large Top's short lines 1,544 again: its tail at VS
       (1, "wire top_l = new_px_line ? swap_r : sw_held;", "wire top_l = top_a;"),      # the game's screen swap taken per frame, not per line
       (1, "wire ld = lead_line && !h && !obuf;", "wire ld = lead_line && !h;"),        # the lead VS inside Large Bottom's last short line
       (0, "k <= S21 && s21b_l ? 8'hFE : 8'd0", "k <= S21 && s21b_l ? 8'hFF : 8'd0"),   # Large Bottom without its pad line
       (0, "(lead_line && !(lt_lead && h))", "lead_line"),                              # Large Top: DS line 2's second half's HS back (579 HS)
       (0, "s21_l && (obuf || (lt_lead && !h))", "s21_l && obuf"),                      # Large Top: VS and the lead line slow again
       (0, "dbl_l ? d[10:9] == 2'd0 :", "dbl_l ? !d[9] :"),                             # the fast lead half line's DE again at its end
       (0, "(obuf || pic_line || black) && !(pad_now && !pad_s)", "(obuf || pic_line || black)")]   # every pad out: switches odd (963)
os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
D = ROOT / 'build/video_layout'
DUMP = next((a.split('=', 1)[1] for a in sys.argv[1:] if a.startswith('--dump=')), '')
M = '0123456789abc'      # the bench's modes
ARGS = [a for a in sys.argv[1:] if a.startswith('+')]
ONLY = next((a.split('=', 1)[1] for a in sys.argv[1:] if a.startswith('--only=')), '')


def pairs():
    """every mode after every other one, once: an Euler circuit"""
    left = {a: [b for b in M if b != a] for a in M}; st, out = [M[0]], []
    while st:
        if left[st[-1]]: st.append(left[st[-1]].pop())
        else: out.append(st.pop())
    assert len(out) == 157 and len({(a, b) for a, b in zip(out, out[1:])}) == 156
    return ''.join(reversed(out))


def build(src, nolead, tag):
    d = D / tag; d.mkdir(parents=True, exist_ok=True); (d / 'new.sv').write_text(src)
    r = subprocess.run(['nice', '-n', '10', str(ROOT / 'tools/verilator-locked'), '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '8', '-O3', '-CFLAGS', '-O2 -march=native', '--top-module', 'tb_video_layout',
                        f'-GNOLEAD={nolead}', '--Mdir', str(d / 'obj'), str(ROOT / 'sim/pocket_ds/tb_video_layout.sv'), str(d / 'new.sv')], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-3000:])
    return d


def go(d, seq, frames, extra=()):
    a = ARGS if any(x.startswith('+seq=') for x in ARGS) else ['+seq=' + seq] + ARGS
    return subprocess.run(['nice', '-n', '10', str(d / 'obj/Vtb_video_layout'), f'+frames={frames}', *a, *extra], capture_output=True, text=True).stdout


def line(o): return next((l for l in o.splitlines() if 'LAYOUT' in l), o[-500:])


good = (ROOT / 'rtl/pocket/nds_video.sv').read_text(); bad = False; P = pairs()
SHORT = '01213141516171819101a1b0c010'                                   # (for the planted bugs: Large Bottom to each kind of layout)
for _, a, _ in MUT: assert good.count(a) in (1, 2), (good.count(a), a)         # (2: the picture's stage is there with ROOM and without: planted in both)
with ThreadPoolExecutor(2) as ex:                                   # (builds one at a time, runs two)
    if '--only-mutants' not in sys.argv:
        g = [build(good, n, f'good{n}') for n in (1, 0)]
        dump = ['+dump=' + DUMP] if DUMP else []
        fs = [ex.submit(go, g[0], P, 880, dump), ex.submit(go, g[0], P[1:-1] + P[-1] + P[1], 880), ex.submit(go, g[1], P, 880)]     # (the second: each switch at the other hold)
        for t, f in zip(('without the lead line', 'the same, other holds', 'with it (as before)'), fs):
            o = f.result(); bad |= 'LAYOUT PASS' not in o
            print(t + ': ' + '\n'.join(l for l in o.splitlines() if l.startswith(('ERROR', 'ODD')))[:600] + line(o), flush=True)
    if not bad and '--no-mutants' not in sys.argv:
        s0 = build(good, 1, 's1'), build(good, 0, 's0')
        for n, ph, f in [(n, ph, ex.submit(go, s0[1 - n], SHORT, 160, [f'+ph={ph}'])) for n in (1, 0) for ph in (0, 1)]:
            o = f.result(); ok = 'LAYOUT PASS' in o; bad |= not ok; print(f'clean, the short run, NOLEAD {n}, phase {ph}: ' + ('PASS' if ok else line(o)), flush=True)
        if bad: sys.exit('the short run is not clean: the planted bugs prove nothing')
        ms = [m for m in MUT if ONLY in m[1]]
        def both(d):                                                # (phase 1: a line's HS is taken in its first clock)
            o = go(d, SHORT, 160); return o if 'LAYOUT FAIL' in o else go(d, SHORT, 160, ['+ph=1'])
        fs = [ex.submit(both, build(good.replace(a, b), n, f'm{i}')) for i, (n, a, b) in enumerate(ms)]
        for (n, a, b), f in zip(ms, fs):
            o = f.result(); ok = 'LAYOUT FAIL' in o; bad |= not ok
            print(('caught: ' if ok else 'MISSED: ') + f'{a}  ->  {b}  [' + line(o)[:330] + ']', flush=True)
subprocess.run(['rm', '-rf', str(D)])
sys.exit(bad)
