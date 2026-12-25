#!/usr/bin/env python3
"""SAVE_DRY 0 is the logic before it: nds_apf_host and nds_save_read against REF's (yosys, as link_off_eq.py), and a planted bug in each, which must fail."""
import subprocess, sys, os, re, shutil
from pathlib import Path
R = Path(__file__).resolve().parents[3]; REF = sys.argv[1] if len(sys.argv) > 1 else '739992825'; D = R / 'build/dry_eq'; shutil.rmtree(D, ignore_errors=True); D.mkdir(parents=True)
os.environ['PATH'] = os.environ.get('TOOLS', str(Path.cwd() / 'build/tools/oss-cad-suite/bin')) + ':' + os.environ['PATH']
M = {'nds_apf_host': ('-G FC_RAM=1 -G LOG_POS=4 -G PASS_A=0 -G SAVE_FLUSH=1 -G SAVE_POS=6 -G GBA_ID=13 -G LINK_FIX=127', '    output wire sv_start, ', '    input wire sv_dry,\n    output wire sv_start, ',
                      ('sv_bad ? L_KEEP || sv_try', 'sv_bad ? L_KEEP && !sv_dry || sv_try')),
     'nds_save_read': ('-G TWO=1 -G THREE=1 -G SLOT_ID2=9 -G SLOT_ID3=14', '    output wire ready, ', '    output wire dry,\n    output wire ready, ', ('pos <= AHEAD', 'pos < AHEAD'))}
DEP = ' '.join(str(R / x) for x in ('rtl/pocket/nds_sig.sv', 'rtl/pocket/nds_cdc.sv')); bad = 0
for m, (par, a, b, bug) in M.items():
    for mut in (False, True):
        d = D / (m + '_mut' * mut); d.mkdir(); f = f'rtl/pocket/{m}.sv'
        old = subprocess.run(['git', 'show', f'{REF}:{f}'], cwd=R, capture_output=True, text=True, check=True).stdout; new = (R / f).read_text()
        assert old.count(a) == 1; old = old.replace(a, b)
        if m == 'nds_save_read': old = old.replace('    localparam integer AHEAD', "    assign dry = 1'b0;\n    localparam integer AHEAD", 1)
        if mut: assert new.count(bug[0]) == 1; new = new.replace(*bug)
        ini = lambda s: re.sub(r'(?ms)^initial begin.*?^end', lambda x: x.group(0).replace('<=', '='), s)
        (d / 'old.sv').write_text(ini(old)); (d / 'new.sv').write_text(ini(new))
        rd = lambda k: (f'read_slang --allow-use-before-declare -D ALTERA_RESERVED_QIS --top {m} {par} {DEP} {d}/{k}.sv\nhierarchy -top {m}\nproc\nflatten\nopt -full\nmemory_dff\nmemory_collect\nopt_clean\nrename {m} {k}\ndesign -stash {k}\n')
        (d / 'eq.ys').write_text('plugin -i slang\n' + rd('old') + rd('new') + 'design -copy-from old -as gold old\ndesign -copy-from new -as gate new\nasync2sync\nopt -full gold\nopt -full gate\n'
            'equiv_make gold gate eq\nhierarchy -top eq\ncutpoint eq/t:$mem_v2\nequiv_simple\nequiv_induct -seq 2\nequiv_status -assert\n')
        r = subprocess.run(['nice', '-n', '10', 'yosys', '-Q', '-l', str(d / 'log'), str(d / 'eq.ys')], capture_output=True, text=True); t = (d / 'log').read_text()
        ran = 'Executing EQUIV_STATUS' in t; ok = r.returncode == 0 and 'Equivalence successfully proven' in t; good = ran and ok != mut; bad += not good
        print('ok ' if good else 'BAD', m, 'with a planted bug' if mut else '', 'equal' if ok else 'differs' if ran else 'not run', '' if ran else t[-600:], flush=True)
sys.exit(bad != 0)
