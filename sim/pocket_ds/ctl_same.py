#!/usr/bin/env python3
"""The touch buttons, gestures and Mark Points on this tree's firmware against an earlier one's (tb_ctl_same.sv), then planted bugs.

    sim/pocket_ds/ctl_same.py [REF (default c9fb5b712, before Blow)] [--frames N] [--keep]"""
from pathlib import Path
import subprocess, sys
import walk_test as W
ROOT = W.ROOT; D = ROOT / 'build/ctl_same'; A = sys.argv[1:]
N = A[A.index('--frames') + 1] if '--frames' in A else '2000'
REF = A[0] if A and not A[0].startswith('--') else 'c9fb5b712'
C = 'sw/scpu/cache.c'      # (nds_controls' own planted bugs: settings_test.py)
MUT = [(C, 'if (tog && (c_set >> 4 * b & 15) - 1 < K_RUB)', 'if (tog && c_set >> 4 * b & 15)'), (C, '(k = c_set >> 4 * b & 15) - 1 < K_RUB) break;', '(k = c_set >> 4 * b & 15) - 1 <= K_RUB) break;'),
       (C, 'if (b < 4) {', 'if (k) {')]


def fw(name, ref=None, m=None):
    d = D / name; (d / 'sw/scpu').mkdir(parents=True, exist_ok=True)
    for f in ('cache.c', 'rtc.h', 'start.s', 'link.ld'):
        t = subprocess.run(['git', 'show', f'{ref}:sw/scpu/{f}'], cwd=ROOT, capture_output=True, text=True, check=True).stdout if ref else (ROOT / 'sw/scpu' / f).read_text()
        if m and f == 'cache.c': assert t.count(m[1]) == 1, m[1]; t = t.replace(*m[1:])
        (d / 'sw/scpu' / f).write_text(t)
    h, s = W.fw_build(d)
    if h is None: sys.exit(s)
    return h


subprocess.run(['rm', '-rf', str(D)], check=True); a, b = fw('ref', REF), fw('new')
src = [s for s in W.SRCS if s.startswith('rtl/')]
r = subprocess.run([str(ROOT / 'tools/verilator-locked'), '--binary', '--timing', '-O2', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-j', '6', '-CFLAGS', '-O2', '--top-module', 'tb_ctl_same', '--Mdir', str(D / 'obj'),
                    *src, 'sim/pocket_ds/tb_ctl_same.sv'], cwd=ROOT, capture_output=True, text=True)
if r.returncode: sys.exit((r.stdout + r.stderr)[-2500:])


def run(x, seed, n): return subprocess.run([str(D / 'obj/Vtb_ctl_same'), f'+fwa={a}', f'+fwb={x}', f'+frames={n}', f'+verilator+seed+{seed}'], capture_output=True, text=True).stdout


o = run(b, 1, N); print(''.join(x + '\n' for x in o.splitlines() if not x.startswith('- ')), end='', flush=True); bad = 'SAME PASS' not in o
for i, m in enumerate([] if bad else MUT):
    o = run(fw(f'm{i}', None, m), 1, N); ok = 'SAME FAIL' in o; bad |= not ok
    print(('caught: ' if ok else 'MISSED: ') + m[2][:60] + '  [' + next((x for x in o.splitlines() if 'ERROR' in x), '')[:100] + ']', flush=True)
if '--keep' not in A: subprocess.run(['rm', '-rf', str(D)])
sys.exit(bad)
