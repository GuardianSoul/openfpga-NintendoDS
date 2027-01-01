#!/usr/bin/env python3
"""Picture in Picture's canvas (tb_pip.sv): passes on the tree's nds_video.sv, fails on each planted bug.
    sim/pocket_ds/pip_test.py [--lead] [--no-mutants | --only-mutants] [--only=TEXT] [--dump DIR] [+ph=N]
A planted bug counts as caught only if its run ends with a report of wrong pixels, widths, lengths, late lines or odd
intervals, HS counts, canvases that come late or settings left in another layout (200 frames, in two phases of clk_vid, then 900 and the walk through what those
left unseen), and the clean source reports none of them over the same frames. --lead: with the lead line (NOLEAD 0)."""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import re, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]
MUT = [  # (what it breaks, today's text, the planted bug)
    # the small screen's place: its first DS line, the frame buffer it reads, the place held while a canvas goes out
    ("left/right start a line late", "p_mid ? 9'd50 :", "p_mid ? 9'd51 :"),
    ("bottom starts a line early", "cmid ? 9'd117 : 9'd136", "cmid ? 9'd117 : 9'd135"),
    ("top starts a line late", "(cmid ? 9'd246 : 9'd227)", "(cmid ? 9'd246 : 9'd228)"),
    ("the marks start as the left place", "!cv_g || card_l ? 9'd2 :", "!cv_g ? 9'd2 :"),
    ("a cut canvas runs on: an odd interval", "&& (cv_g || pad_s) : live_line", ": live_line"),
    # one HS per DE line (openfpga-NintendoDS pull request 26: the red half row)
    ("canvas: an HS on every line, sent or not", "show || (layout != 0 && !cv_l)", "show || layout != 0"),
    ("canvas: the pad line's HS by the line before's count", "NOLEAD && t_first ? dpar : pad_q", "pad_q"),
    ("the bottom places a frame old", "fpar ^ (cv_g && !card_l && !p_mid)", "fpar ^ (cv_g && !card_l && p_top)"),
    ("bottom and top from the other buffer", "fpar ^ (cv_g && !card_l && !p_mid)", "fpar"),
    ("the canvas never ends for the place", "if (reset || !cv_l || pad_line) act", "if (reset || !cv_l) act"),
    ("middle places: wrong columns", "p_cen ? d[8] ^ d[7]", "p_cen ? !d[8]"),
    ("middle places: picture not shifted", "|| (pip_l && p_cen) ?", "?"),
    ("top middle taken as a side", "p_cen = pos_l[1:0] == 2'd1", "p_cen = pos_l == 3'd1"),
    ("bottom right and top left crossed", "pos_l[1:0] == 2'd0 ? !pos_l[2] : pos_l[2]", "pos_l[2]"),
    # the small screen's rows
    ("9-bit row counter: rows come back", "reg [9:0] orow = 0, frow = 0;", "reg [9:0] orow = 0; reg [8:0] frow = 0;"),
    ("rows past the small screen", "!oy[8] && oy[7:6] != 2'b11", "!oy[8]"),
    ("rows before the small screen", "wire oy_in = !oy[9] && (", "wire oy_in = ("),
    ("first fetch reset only in DS line 2", "if (ov_init && !flip_g", "if (line_start && vcount == 9'd2 && !flip_g"),
    ("small screen only beside the large one", "wire pip_vis = pip_l && pic_line;", "wire pip_vis = pip_l && live_line;"),
    # the canvas and its border (the lines without the large screen are black)
    ("border shows the live screen", "wire [17:0] l = cv_l && !live_line && !x_ln ? 18'd0 : live_q", "wire [17:0] l = live_q"),
    ("left/right canvas a line longer", "cmid ? 9'd246 : 9'd227) && !", "cmid ? 9'd245 : 9'd227) && !"),
    ("top canvas a line longer", "cmid ? 9'd246 : 9'd227) && !", "cmid ? 9'd246 : 9'd226) && !"),
    ("left/right canvas ends early", "9'd214 : 9'd233", "9'd213 : 9'd233"),
    ("bottom canvas ends early", "9'd214 : 9'd233", "9'd214 : 9'd232"),
    ("top canvas ends as the bottom one", "(!cv_l || p_top && !cmid ? 9'd195", "(!cv_l ? 9'd195"),
    ("canvas lines before its start", "wire pic_line = cv_l ? act && !lead_line && !pad_line && (", "wire pic_line = cv_l ? !lead_line && !pad_line && ("),
    # both screens: which one is large, live and written; the marks' own buffer
    ("the large screen always the top one", "gen_layout == 2'd2 || big_b ? top_l : !top_l", "big_b ? top_l : !top_l"),
    ("the small screen a copy of the large one", ": wr_g && px_eng != live_eng;", ": wr_g && px_eng == live_eng;"),
    ("written to one buffer", "((wr_g || flip_g || (STK_FLIP && sflip_g) || ff_w) && fpar)", "((flip_g || (STK_FLIP && sflip_g) || ff_w) && fpar)"),
    ("the marks from the small screen's buffer", "((pip_l && !card_l) || flip_l", "(pip_l || flip_l"),
    ("the small screen written over the marks", "&& !fill && !card_l && !(FF && ff_on);", "&& !fill && !(FF && ff_on);"),
    # what a canvas shows is taken once, between two canvases (hide and show, the maintainer 2026-12-22; first the code before that)
    ("shown at DS line 2: a top place without its first rows", "            pip_l <= cv_g && pip && (card || wr_g || !(pos[2] || pos[1:0] == 2'd3));    // (the bottom places show the frame to come)\n        end", "        end\n        if (line_start && vcount == 2) pip_l <= cv_g && pip;"),
    ("not written while hidden: an old picture", "wr_g <= dbl_in &&", "wr_g <= dbl_in && pip &&"),
    ("the marks end at DS line 2: the small screen in their place", "card_l <= cv_g && card;\n", "end if (line_start && vcount == 2) card_l <= cv_g && card; if (cv_take) begin\n"),
    ("the transparency changes at DS line 0", "pos_l <= pos; mid_l <= X230 && mid; alpha_l <= alpha;", "end if (line_start && vcount == 0) alpha_l <= alpha; if (cv_take) begin pos_l <= pos;"),
    ("the marks' writes off by the setting, not the canvas", "&& !fill && !card_l && !(FF && ff_on);", "&& !fill && !card && !(FF && ff_on);"),
    ("after the marks an old picture", "(card || wr_g || !(pos[2] || pos[1:0] == 2'd3))", "1'b1"),
    ("after the marks the bottom places wait too", "(card || wr_g || !(pos[2] || pos[1:0] == 2'd3))", "(card || wr_g)"),
    ("after the marks left and right don't wait", "!(pos[2] || pos[1:0] == 2'd3))", "!pos[2])"),
    ("the marks wait for the writes", "(card || wr_g ||", "(wr_g ||"),
    ("taken inside a canvas", "(cv_l && !act && pad_line && h)", "(cv_l && h)"),
    ("taken up to the VS: a canvas left out", "(cv_l && !act && pad_line && h)", "(cv_l && !act && h)"),
    ("taken in the pad line itself", "(cv_l && !act && pad_line && h)", "(cv_l && !act && pad_line)"),
    ("taken only as the canvas layout starts", "|| (cv_l && !act && pad_line && h);", ";"),
    ("not taken as the canvas layout starts", "(line_start && vcount == 2 && !(cv_l && cv_g)) ||", ""),
    ("taken at every DS line 2 too", "vcount == 2 && !(cv_l && cv_g)", "vcount == 2"),
    ("the small screen's setting into another layout", "pip_l <= cv_g && pip", "pip_l <= pip"),
    ("the marks' setting into another layout", "card_l <= cv_g && card;", "card_l <= card;"),
    # transparency and the pixel sum
    ("100%: the large screen centered, not left in its place", "pos_l <= pos;", "pos_l <= pip ? pos : 3'd3;"),
    ("100%: the small screen drawn opaque", "pip_l <= cv_g && pip &&", "pip_l <= cv_g && (pip || pos != 3'd3) &&"),
    ("75% drawn as 50%", "xa = op && al != 2'd3 ? s : l", "xa = op ? s : l"),
    ("25% and 50% crossed", "al != 2'd2 ? s : l", "al != 2'd1 ? s : l"),
    ("25% drawn as none", "xc = op && al == 2'd0 ? s : l", "xc = op && !al[1] ? s : l"),
    ("the marks see-through", "cv_l && !card_l && !(FF && ffd_l) ? alpha_l", "cv_l && !(FF && ffd_l) ? alpha_l"),
    ("the marks' clear pixels drawn", "wire op = buf1 && (!card_l || c[5]);", "wire op = buf1;"),
    ("red sum", "{2'b0, xc[5:0]}", "{2'b0, xb[5:0]}"), ("green sum", "{2'b0, xc[11:6]}", "{2'b0, xb[11:6]}"),
    ("blue sum", "{2'b0, xc[17:12]}", "{2'b0, xb[17:12]}"),
    ("small screen's red low bits", "op ? mr[6:5] : mr[7:6]", "mr[7:6]"), ("small screen's blue low bits", "op ? mb[6:5] : mb[7:6]", "mb[7:6]"),
    # the canvas's first row right after VS, its last row the last line (NOLEAD)
    ("canvas: the black lead line back", "((lead_line && !NOLEAD) || pad_line)", "(lead_line || pad_line)"),
    ("canvas: its last row black", "wire black = ((lead_line && !NOLEAD) || pad_line) && !h;", "wire black = ((lead_line && !NOLEAD) || pad_line) && !h || cv_l && h && dl == (p_top ? 9'd194 : p_mid ? 9'd213 : 9'd232);"),
    ("canvas: cut without a look at the count, never even", "&& (cv_g || pad_s) : live_line", "&& (cv_g || !pad_s) : live_line"),
    # what the scaler takes: the slot word, a line's width, the repeated pixels
    ("scaler slot 1, not 5", "dbl_l && one ? 3'd5", "dbl_l && one ? 3'd1"),
    ("slot word inside the line", "(dbl_l ? 3'd2 : 3'd1)", "3'd1"),
    ("a line one pixel short", "wire win = dbl_l ? d[10:9] == 2'd0", "wire win = dbl_l ? d[10:9] == 2'd0 && d[8:0] != 9'h1FF"),
    ("repeated pixels not skipped", "vs <= 1'b0; skip <= 1'b1;", "vs <= 1'b0; skip <= 1'b0;"),
]
# lines the source says twice, or that guard a case the rest rules out: without them nothing may change, on any clock of any
# output (the checksum), and no line may count as late
SAME = [("orow not reset with frow (620e76100): the marks come between canvases since 2026-12-22, their picture frames later", "begin orow <= 10'h3FF; frow <= 10'h3FF; end", "frow <= 10'h3FF;"),
        ("pad line's second half shown: act is off there already", "wire pic_line = cv_l ? act && !lead_line && !pad_line && (", "wire pic_line = cv_l ? act && !lead_line && (")]
args = [a for a in sys.argv[1:] if a.startswith('+')]
ONLY = next((a.split('=', 1)[1] for a in sys.argv[1:] if a.startswith('--only=')), '')   # (just the planted bugs whose text has it)
MUT = [m for m in MUT if ONLY in m[0] + m[1]]; SAME = [m for m in SAME if ONLY in m[0] + m[1]]
if '--dump' in sys.argv: args.append('+dump=' + sys.argv[sys.argv.index('--dump') + 1])
SUM = re.compile(r'outputs ([0-9a-f]{8})')
REP = re.compile(r'PIP (?:PASS|FAIL): .*? (\d+) wrong pixels, (\d+) with a wrong width or slot, (\d+) of a wrong length, (\d+) late lines, (\d+) late canvases .*?(\d+) settings left; (\d+) canvases without .*?; (\d+) VS intervals, (\d+) odd')


def build(src, d):
    d.mkdir(parents=True, exist_ok=True); (d / 'new.sv').write_text(src)
    r = subprocess.run(['nice', '-n', '10', str(ROOT / 'tools/verilator-locked'), '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '4', '-O3', '--top-module', 'tb_pip', *(['-GNOLEAD=0'] if '--lead' in sys.argv else []),
                        '--Mdir', str(d / 'obj'), str(ROOT / 'sim/pocket_ds/tb_pip.sv'), str(d / 'new.sv')], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-3000:])
    return d


RUNS = {200: ['+frames=200', '+walk=0'], 'phase 1, 200': ['+frames=200', '+walk=0', '+ph=1'], 900: ['+frames=900']}     # (900: and the walk)
def go(d, a=()): return subprocess.run(['nice', '-n', '10', str(d / 'obj/Vtb_pip'), *a], capture_output=True, text=True).stdout


def faults(o):
    m = REP.search(o)
    if not m: return None                       # no report: neither clean nor caught
    n = [int(x) for x in m.groups()]
    return ', '.join(f'{v} {k}' for v, k in zip(n[:7] + n[8:], ('pixels', 'widths/slots', 'lengths', 'late lines', 'late canvases', 'settings left', 'HS counts', 'odd')) if v)


def mutant(d):
    for f in RUNS:
        w = faults(go(d, RUNS[f]))
        if w is None: return False, f'no report at {f} frames'
        if w: return True, f'{f} frames: {w}'
    return False, 'nothing wrong in 900 frames'


D = ROOT / 'build/pip_test'; good = (ROOT / 'rtl/pocket/nds_video.sv').read_text(); bad = False
for _, a, _ in MUT + SAME: assert good.count(a) == 1, (good.count(a), a)
g = build(good, D / 'good')
if '--only-mutants' not in sys.argv: out = go(g, args); print(out[-1500:], flush=True); bad = 'PIP PASS' not in out
if not bad and '--no-mutants' not in sys.argv:
    with ThreadPoolExecutor(2) as ex: outs = [ex.submit(go, g, RUNS[f]) for f in RUNS]
    for f, o in zip(RUNS, outs):
        o = o.result(); print(o[-1500:]); bad |= f == 900 and 'PIP PASS' not in o; w = faults(o); ref = SUM.findall(o); print(f'clean, {f} frames: {w if w else "no report" if w is None else "nothing wrong"}', flush=True); bad |= w != ''
    if bad: sys.exit('the clean source is not clean: the planted bugs prove nothing')
    n = 0
    with ThreadPoolExecutor(2) as ex:                                                       # builds one at a time, runs two
        fs = [ex.submit(mutant, build(good.replace(a, b), D / f'm{i}')) for i, (_, a, b) in enumerate(MUT)]
        for i, ((t, a, b), f) in enumerate(zip(MUT, fs)):
            ok, w = f.result(); n += ok; print(f'{i + 1} {"caught" if ok else "MISSED"}: {t} [{w}]', flush=True)
    print(f'{n} of {len(MUT)} caught'); bad = n != len(MUT)
    for i, (t, a, b) in enumerate(SAME):
        o = go(build(good.replace(a, b), D / f's{i}'), RUNS[900]); s = SUM.findall(o); ok = s == ref and len(s) == 1 and faults(o) == ''; bad |= not ok
        print(f'{"no effect" if ok else "DIFFERS"}: {t} [900 frames: outputs {s}, clean {ref}]', flush=True)
subprocess.run(['rm', '-rf', str(D)])
sys.exit(bad)
