#!/usr/bin/env python3
"""Blow on the whole Pocket model: a DS program (sw/tests/blow) samples the microphone at 8 kHz while the bench holds B, set to Blow, in touch
mode, twice. docs/results/mic-blow-20261228

    sim/pocket_ds/blow_core_test.py [run.py's options, e.g. --build-only or --no-build]"""
from pathlib import Path
import os, re, subprocess, sys
ROOT = Path(__file__).resolve().parents[2]; OUT = ROOT / 'build/blow_core'
os.environ.setdefault('SIM_CFLAGS', '-O2 -march=native'); OUT.mkdir(parents=True, exist_ok=True)
subprocess.run(['make', '-s', 'build/ds-tests/blow.nds'], cwd=ROOT, check=True)
cmd = [sys.executable, str(ROOT / 'sim/pocket_ds/run.py'), '--obj-root', str(OUT / 'obj'), '--out', str(OUT / 'run'), '--nodebug', '--rom', str(ROOT / 'build/ds-tests/blow.nds'), '--frames', '50'] + sys.argv[1:]
for p in ('skipfw', 'timeout_ms=20000', 'blowkey', 'gest_a=1', 'gest_b=9'): cmd += ['--plus', p]
r = subprocess.run(cmd, capture_output=True, text=True, cwd=ROOT); o = r.stdout + r.stderr; (OUT / 'log').write_text(o)
if '--build-only' in sys.argv: print(o.strip()); sys.exit(r.returncode)
v = [x for _, x in re.findall(r'^value (\d+) (\d+)', o, re.M)]
print('  ' + ', '.join(f'{n} {x}' for n, x in zip(['A7'] + [f'{b} {n}' for b in ('12 bits:', '8 bits:') for n in ('quiet before', 'noise', 'away from the limits', 'same as before', 'sides', 'silent after')] + ['keys'], v)))
ok = bool(re.search(r'^PASS$', o, re.M)); print('BLOW CORE', 'PASS' if ok else 'FAIL'); sys.exit(not ok)
