#!/usr/bin/env python3
"""nds_video with NOLEAD 0 is the logic before it: the working tree's against REF's (yosys, sequential equivalence by induction over every
register and output), with core_top_ds's parameters and with all of them 0. With NOLEAD 1 it must differ.
    sim/pocket_ds/lead_off_eq.py [REF]"""
import os, shutil, subprocess, sys
from pathlib import Path
R = Path(__file__).resolve().parents[2]; REF = sys.argv[1] if len(sys.argv) > 1 else 'a29d5da2c'
D = R / 'build/lead_off_eq'; shutil.rmtree(D, ignore_errors=True); D.mkdir(parents=True)
os.environ['PATH'] = os.environ.get('TOOLS', str(Path.cwd() / 'build/tools/oss-cad-suite/bin')) + ':' + os.environ['PATH']
F = 'rtl/pocket/nds_video.sv'; good = True
(D / 'old.sv').write_text(subprocess.run(['git', 'show', f'{REF}:{F}'], cwd=R, capture_output=True, text=True, check=True).stdout)
shutil.copy(R / F, D / 'new.sv')
for name, par, lead, want in (("core_top_ds's parameters", '-G VID2X=1 -G S21=1 -G STK_FLIP=1 -G FF=1', '-G NOLEAD=0', True), ('all 0', '', '-G NOLEAD=0', True),
                              ("core_top_ds's parameters, NOLEAD 1", '-G VID2X=1 -G S21=1 -G STK_FLIP=1 -G FF=1', '-G NOLEAD=1', False)):
    rd = lambda k, g: (f'read_slang --allow-use-before-declare --top nds_video {g} {D}/{k}.sv\nhierarchy -top nds_video\nproc\nflatten\nopt -full\nmemory_dff\nmemory_collect\nmemory_map -rom-only\nopt_clean\nrename nds_video {k}\ndesign -stash {k}\n')
    (D / 'eq.ys').write_text('plugin -i slang\n' + rd('old', par) + rd('new', par + ' ' + lead) + 'design -copy-from old -as gold old\ndesign -copy-from new -as gate new\n'
        'opt -full gold\nopt -full gate\nequiv_make gold gate eq\nhierarchy -top eq\ncutpoint eq/t:$mem_v2\nequiv_simple\nequiv_induct -seq 2\nequiv_status -assert\n')
    (D / 'log').unlink(missing_ok=True)
    r = subprocess.run(['nice', '-n', '10', 'yosys', '-Q', '-l', str(D / 'log'), str(D / 'eq.ys')], capture_output=True, text=True); t = (D / 'log').read_text()
    ran = 'Executing EQUIV_STATUS pass' in t; ok = r.returncode == 0 and 'Equivalence successfully proven' in t; good &= ran and ok == want
    print(('ok  ' if ran and ok == want else 'BAD ') + name + ': ' + ('equal' if ok else 'differs' if ran else 'not run') + ' ' +
          ' | '.join([l.strip() for l in (t + r.stderr).splitlines() if 'Of those cells' in l or 'ERROR' in l or ': error' in l][-2:])[:300], flush=True)
print('LEAD OFF ' + ('PASS' if good else 'FAIL')); shutil.rmtree(D); sys.exit(not good)
