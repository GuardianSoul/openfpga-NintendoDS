#!/usr/bin/env python3
"""tb_bios_slots.sv: every mix of files in common/ and common/bios/ (64), then a planted bug that must be caught."""
from pathlib import Path
import os, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]; os.environ['PATH'] += ':' + str(Path.cwd() / 'build/tools/oss-cad-suite/bin')
bad = 0
for d in ('', '+define+APF_HOST_BIOS_MUT'):
    D = ROOT / ('build/bios_slots' + ('_mut' if d else ''))
    r = subprocess.run(['verilator', '--binary', '--timing', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '4', '--top-module', 'tb_bios_slots', '--Mdir', str(D), *([d] if d else []),
                        str(ROOT / 'sim/pocket_ds/tb_bios_slots.sv'), str(ROOT / 'rtl/pocket/nds_sig.sv'), str(ROOT / 'rtl/pocket/nds_apf_host.sv'), '-y', str(ROOT / 'rtl/pocket'), '-y', str(ROOT / 'rtl/common')], capture_output=True, text=True)
    if r.returncode: sys.exit((r.stdout + r.stderr)[-2500:])
    o = [subprocess.run([str(D / 'Vtb_bios_slots'), f'+m={m}'], capture_output=True, text=True).stdout for m in range(64)]
    f = [x.splitlines()[0] for x in o if 'PASS' not in x]
    print('mutant' if d else 'good', f'{64 - len(f)} of 64 pass', f[:2]); bad |= (not f) if d else bool(f)
print('BIOS SLOTS', 'FAIL' if bad else 'PASS'); sys.exit(bad)
