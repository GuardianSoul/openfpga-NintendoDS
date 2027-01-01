#!/usr/bin/env python3
"""Fast Forward's frames and pictures (tb_ff.sv: nds_ff, nds_video), then planted bugs it must catch.

    sim/pocket_ds/ff_test.py [--lead] [--no-wait] [--no-mutants | --mutants] [--only=LAYOUT] [ROUNDS]     (a round is a layout, 11 of them; two halves run side by side; --lead: with the lead line, NOLEAD 0;
                                                                             --no-wait: nds_ff's WAIT2D 0)
"""
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
D = ROOT / 'build/ff_test'
N = int(next((a for a in sys.argv[1:] if a.isdigit()), '11'))
FF, VID = 'rtl/ds/nds_ff.sv', 'rtl/pocket/nds_video.sv'
# (the round, a layout, that shows it; what)
MUT = [(0, '+define+FF_FREE_MUT', None, None, None),                       # a frame drawn into the buffer that is shown
       (0, '+define+FF_SYNC_MUT', None, None, None),                       # off without waiting for the output's raster
       (0, '+define+FF_SWAP_MUT', None, None, None),                       # the frame without a new 3D picture drawn too
       (0, '+define+FF_RDY_MUT', None, None, None),                        # a drawn line passes before the next one's 3D is ready
       (0, '+define+FF_W2FIRST_MUT', None, None, None),                    # WAIT2D: the raster waits for a line in the frame that is shown live too
       (1, '+define+FF_W2SS_MUT', None, None, None),                       # ... while the save program runs
       (0, '+define+FF_W2LIM_MUT', None, None, None),                      # ... for a line that never begins
       (0, '+define+FF_W2CLR_MUT', None, None, None),                      # ... by what the frames before have saved: this one gets longer than the DS's
       (0, None, FF, "(o_214 && o_end) || wait2d;", "(o_214 && o_end);"),    # ... or for none
       (0, None, FF, "!first && !cap && rdy", "rdy"),                      # the first frame and a captured one pass faster too
       (1, None, FF, "&& rdy) && idle && !ss_busy && !slow;", "&& rdy) && idle && !ss_busy;"),   # ... while the game saves
       (0, None, FF, "wn[4] && wn[2])) begin", "wn[4] && wn[1])) begin"),     # the mark's speed over 18 pictures, not 20
       (0, None, VID, "FF && ff_on && bot_px", "FF && bot_px"),           # the mark while off
       (1, None, VID, "{4'd6, 3'd2}: mk_f = 3'b100", "{4'd6, 3'd2}: mk_f = 3'b101"),       # a 6 like an 8
       (0, None, VID, "FF && (w_busy || w_pend)", "1'b0"),                 # ... before nds_video has stored the line
       (10, None, VID, "s21b_g ? 9'd194 : 9'd2);", "s21b_g ? 9'd195 : 9'd2);"),       # Large Bottom's a line late
       (1, None, VID, "s21b_g ? 9'd194 : 9'd2);", "s21b_g ? 9'd0 : 9'd0);"),   # the buffer changed at line 0: the gap's last lines tear
       (0, None, VID, "stage_p[{ff_w ? px_scr : px_line[0], px_x}]", "stage_p[{px_line[0], px_x}]"),      # both screens' lines in one half of the stage
       (0, None, VID, "((lead_line && !NOLEAD) || pad_line)", "(lead_line || pad_line)"),     # the black line before the picture back
       (2, None, VID, "vcount == 9'd194 ? 8'd62 : 8'd254", "vcount == 9'd194 ? 8'd62 : 8'd255")]   # the live screen's lines one off


def run(tag, parts, define=None, file=None, old=None, new=None):
    d = D / tag; shutil.rmtree(d, ignore_errors=True); d.mkdir(parents=True)
    src = []
    for f in (FF, VID):
        s = (ROOT / f).read_text()
        if f == file:
            assert s.count(old) == 1, old
            s = s.replace(old, new)
        (d / Path(f).name).write_text(s); src.append(str(d / Path(f).name))
    r = subprocess.run(['verilator', '--binary', '--timing', '--assert', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '8', '-O3', '-CFLAGS', '-O2 -march=native', '--top-module', 'tb_ff', '-GW2=' + ('0' if '--no-wait' in sys.argv else '1'), *(['-GNOLEAD=0'] if '--lead' in sys.argv else []),
                        '--Mdir', str(d / 'obj'), *([define] if define else []), str(ROOT / 'sim/pocket_ds/tb_ff.sv'), *src], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-3000:])
    ps = [subprocess.Popen([str(d / 'obj/Vtb_ff'), f'+from={a}', f'+rounds={n}', *(['+idle'] if define else []), f'+verilator+seed+{a + 1}'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) for a, n in parts]
    o = [p.communicate()[0].split('- /home')[0] for p in ps]; shutil.rmtree(d)
    return o


ONE = next((int(a[7:]) for a in sys.argv[1:] if a.startswith('--only=')), None)
out = [] if '--mutants' in sys.argv else run('good', [(0, (N + 1) // 2), ((N + 1) // 2, N // 2)] if ONE is None else [(ONE, 1)]); print('\n'.join(out), flush=True); bad = any('FF PASS' not in o or 'Error' in o for o in out)
if not bad and '--no-mutants' not in sys.argv:
    # two at a time
    def one(i): return run(f'mut{i}', [(MUT[i][0], 1)], *MUT[i][1:])[0]
    with ThreadPoolExecutor(2) as ex: res = list(ex.map(one, range(len(MUT))))
    for m, o in zip(MUT, res):
        ok = 'FF PASS' not in o or 'Error' in o; bad |= not ok
        print(('caught: ' if ok else 'MISSED: ') + (m[1] or m[3]) + '  [' + next((l for l in o.splitlines() if 'ERROR' in l or 'Error' in l), '')[:110] + ']', flush=True)
sys.exit(bad)
