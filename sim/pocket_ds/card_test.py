#!/usr/bin/env python3
"""Touch: Mark Points' help card: the picture from the real firmware (walk_test.py --card) shown by nds_video, which
must otherwise equal its version before the card (tb_card.sv); then the same with planted bugs, which must fail.

    sim/pocket_ds/card_test.py CARD.hex [--ppm OUT.ppm] [--no-mutants]
"""
from pathlib import Path
import os, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]
BASE = 'b8f5b4b68'      # nds_video before the card (pip's corners were 1-4, 0 hidden)
MUT = [("qy[8:7] != 2'b11 && !qy[0]", "qy[8:7] != 2'b11"),
       ("card_l ? oy[8:7] != 2'b11 :", "card_l ? !oy[8] :"),
       ("(card_l || d[8] == pip_right)", "(d[8] == pip_right)"),
       ("card_l ? oy[1] :", "card_l ? oy[0] :"),
       ("card_l ? d[8:2] :", "card_l ? d[7:1] :"),
       ("card_l ? d[1] :", "card_l ? d[0] :"),
       ("buf1 && (!card_l || c[5])", "buf1"),
       ("(pip_g != 0 && !card_g)", "pip_g != 0"),
       ("((pip_l != 0 && !card_l) || flip_l)", "(pip_l != 0 || flip_l)"),
       ("pip_bot = pip_l[1], pip_right = pip_l[1] ^ pip_l[0]", "pip_bot = pip_l[1], pip_right = pip_l[0]")]

os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')


def run(src, card, ppm=None):
    d = ROOT / 'build/card_test'; d.mkdir(parents=True, exist_ok=True)
    old = subprocess.run(['git', 'show', BASE + ':rtl/pocket/nds_video.sv'], cwd=ROOT, capture_output=True, text=True, check=True).stdout
    (d / 'old.sv').write_text(old.replace('module nds_video', 'module old_nds_video'))
    (d / 'new.sv').write_text(src)
    (d / 'card.hex').write_text(open(card).read().replace('@38', '@'))     # (BUF_W off tb_walk's addresses)
    r = subprocess.run(['verilator', '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '4', '-O3', '--top-module', 'tb_card',
                        '--Mdir', str(d / 'obj'), str(ROOT / 'sim/pocket_ds/tb_card.sv'), str(d / 'old.sv'), str(d / 'new.sv')], capture_output=True, text=True)
    if r.returncode: sys.exit('build failed: ' + (r.stdout + r.stderr)[-3000:])
    return subprocess.run([str(d / 'obj/Vtb_card'), f'+card={d / "card.hex"}'] + ([f'+ppm={ppm}'] if ppm else []), capture_output=True, text=True).stdout


card = str(Path(sys.argv[1]).resolve())
ppm = sys.argv[sys.argv.index('--ppm') + 1] if '--ppm' in sys.argv else None
good = (ROOT / 'rtl/pocket/nds_video.sv').read_text()
out = run(good, card, ppm); print(out); bad = 'CARD PASS' not in out
if not bad and '--no-mutants' not in sys.argv:
    for a, b in MUT:
        assert good.count(a) == 1, a
        ok = 'CARD FAIL' in run(good.replace(a, b), card); bad |= not ok
        print(('caught: ' if ok else 'MISSED: ') + a)
subprocess.run(['rm', '-rf', str(ROOT / 'build/card_test')])
sys.exit(bad)
