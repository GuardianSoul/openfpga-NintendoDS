#!/usr/bin/env python3
"""The cursor's two shapes in nds_video (tb_cursor.sv), the cross and Blow's microphone, against bitmaps made here; then planted bugs.

    sim/pocket_ds/cursor_test.py
"""
import os, shutil, subprocess, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
V = 'rtl/pocket/nds_video.sv'
MIC = ('.............', '.....###.....', '.....###.....', '.....###.....', '...#.###.#...', '...#.###.#...', '...#.###.#...', '...#.....#...',
       '....#####....', '......#......', '......#......', '....#####....', '.............')
MUT = [("4'd7: mic_r = {7'b0001000,", "4'd7: mic_r = {7'b0000000,"), ("mic_area = ax6 && ay6 && mic_w", "mic_area = ax6 && mic_w"),
       ("mic_area = ax6 && ay6 && mic_w", "mic_area = ay6 && mic_w"), ("3'(4'd6 - dx[3:0])", "3'(4'd7 - dx[3:0])"),
       ("wire cur_core = mic ? mic_core : crs_core,", "wire cur_core = crs_core,"), ("mic || cur_col == 3'd2", "cur_col == 3'd2")]
D = ROOT / 'build/cursor_test'


def grow(m):        # the outline: the pixels around it
    return [[any(0 <= y + j < 13 and 0 <= x + i < 13 and m[y + j][x + i] for i in (-1, 0, 1) for j in (-1, 0, 1)) for x in range(13)] for y in range(13)]


def run(tag, a=None, b=None):
    d = D / tag; shutil.rmtree(d, ignore_errors=True); d.mkdir(parents=True); s = (ROOT / V).read_text()
    if a:
        assert s.count(a) == 1, a
        s = s.replace(a, b)
    (d / 'nds_video.sv').write_text(s)
    mic = [[c == '#' for c in r] for r in MIC]
    cross = [[(x == 6 and 1 <= y <= 11 or y == 6 and 1 <= x <= 11) for x in range(13)] for y in range(13)]
    carea = [[(5 <= y <= 7 or 5 <= x <= 7) and (x, y) != (6, 6) for x in range(13)] for y in range(13)]
    t = ''
    for name, sh in (('core_ref', (cross, mic)), ('area_ref', (carea, grow(mic)))):
        t += f'reg [12:0] {name} [0:1][0:12];\ninitial begin\n' + ''.join(f"    {name}[{k}][{y}] = 13'd{sum(bool(v) << x for x, v in enumerate(m[y]))};\n" for k, m in enumerate(sh) for y in range(13)) + 'end\n'
    (d / 'cur_ref.svh').write_text(t)
    src = [str(ROOT / 'sim/pocket_ds/tb_cursor.sv'), str(d / 'nds_video.sv'), *(str(p) for p in EXTRA)]
    r = subprocess.run(['verilator', '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '4', '--top-module', 'tb_cursor', '-I' + str(d), '-I' + str(ROOT / 'rtl/pocket'),
                        '--Mdir', str(d / 'obj'), *src], capture_output=True, text=True)
    if r.returncode:
        sys.exit('build failed: ' + (r.stdout + r.stderr)[-2500:])
    o = subprocess.run([str(d / 'obj/Vtb_cursor')], capture_output=True, text=True).stdout; shutil.rmtree(d); return o


EXTRA = [ROOT / 'rtl/pocket/nds_cdc.sv']
o = run('good'); print(o.split('- /')[0]); bad = 'CURSOR PASS' not in o
if not bad:
    for i, (a, b) in enumerate(MUT):
        o = run(f'mut{i}', a, b); ok = 'CURSOR FAIL' in o; bad |= not ok
        print(('caught: ' if ok else 'MISSED: ') + b, flush=True)
sys.exit(bad)
