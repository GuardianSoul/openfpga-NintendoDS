#!/usr/bin/env python3
"""nds_video ROOM (docs/results/room-blocks-20261231): the outputs equal on every clock to REF's, with every parameter of the card, in every layout, with
Picture in Picture at every place and transparency, the marks, the cursor and Fast Forward (tb_video_eq.sv, VEQ_ROOM), the line start at each of the video
clock's four clocks (seed 1: 0, 2: 1, ...); then planted bugs, which must fail (at one of the four). The good runs count which pairs of color values the blend
has shown.

    sim/pocket_ds/video_room.py REF BUILD_DIR [--seeds=4] [--frames=300] [--no-mutants | --mutants] [--only=TEXT]
"""
from pathlib import Path
import os, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]
REF, OUT = sys.argv[1], Path(sys.argv[2]).resolve()
opt = dict(a[2:].split('=', 1) for a in sys.argv[3:] if '=' in a)
SEEDS, FRAMES, ONLY = int(opt.get('seeds', 4)), int(opt.get('frames', 300)), opt.get('only', '')
os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
MUT = [("wire [15:0] w_pix = w_live ?", "wire [15:0] w_pix = STK_FLIP && sflip_g ?"),                 # the bottom screen's lines from the live RAM
       ("wi, !w_rd}];\n        end", "wi, w_rd}];\n        end"),                                        # the stage's pair
       ("if (w_rd_d) w_hold <= ROOM ? w_pix : live565;", "if (w_rd_d) w_hold <= live565;")]


def run(src, name, seeds, frames, stop=lambda o: False):
    D = OUT / name
    D.mkdir(parents=True, exist_ok=True)
    old = subprocess.run(['git', 'show', REF + ':rtl/pocket/nds_video.sv'], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    (D / 'old.sv').write_text(old.replace('module nds_video', 'module old_nds_video'))
    (D / 'new.sv').write_text(src)
    G = ['-GVID2X=1', '-GS21=1', '-GSTK_FLIP=1', '-GSAME=1', '-GFF=1', '-GFFON=1', '-GNOLEAD=1', '-GROOM=1', '-GFRAMES=%d' % frames]
    r = subprocess.run([str(ROOT / 'tools/verilator-locked') if (ROOT / 'tools/verilator-locked').exists() else 'verilator', '--binary', '--timing', '-Wno-fatal', '-Wno-lint',
                        '-Wno-style', '-j', '4', '-O3', '--top-module', 'tb_video_eq', '-CFLAGS', '-O2', '--Mdir', str(D / 'obj'), *G, '+define+VEQ_SAME', '+define+VEQ_POS',
                        '+define+VEQ_ROOM', str(D / 'old.sv'), str(D / 'new.sv'), str(ROOT / 'sim/pocket_ds/tb_video_eq.sv')], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-3000:])
    out = []
    for s in range(1, seeds + 1):
        out.append(subprocess.run([str(D / 'obj/Vtb_video_eq'), '+verilator+seed+%d' % s, '+phase=%d' % ((s - 1) % 4)], capture_output=True, text=True).stdout)
        if stop(out[-1]): break
    return out


good, bad = (ROOT / 'rtl/pocket/nds_video.sv').read_text(), False
if '--mutants' not in sys.argv:
    for s, o in enumerate(run(good, 'same', SEEDS, FRAMES), 1):
        print('seed %d: %s' % (s, o.strip()[-600:]), flush=True); bad |= 'VIDEO PASS' not in o
if '--no-mutants' not in sys.argv:
    for a, b in MUT:
        if ONLY not in a: continue
        assert good.count(a) == 1, a
        o = run(good.replace(a, b), 'mut', 4, 80, lambda x: 'VIDEO FAIL' in x)[-1]; ok = 'VIDEO FAIL' in o; bad |= not ok
        print(('caught: ' if ok else 'MISSED: ') + a + ' -> ' + b + '  [' + next((l for l in o.splitlines() if 'ERROR' in l), '')[:90] + ']', flush=True)
print('video_room: ' + ('FAIL' if bad else 'PASS'))
sys.exit(bad)
