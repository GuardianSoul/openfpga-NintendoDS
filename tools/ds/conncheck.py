#!/usr/bin/env python3
"""Connections lost in the full core: Verilator's missing pins, undriven signals and implicit nets of each REF's rtl/
(each with its own sources, sim/pocket_ds/run.py and testbench), as far as BASE does not have them. Exit 1 if there are any.

    tools/ds/conncheck.py BASE REF...        about 15 s a ref

Why: on 2026-12-22 a comment swallowed the ROM cache's reset, fc_sel and fc_slot in core_top_ds.sv (cb61441b2); every
bench that drives the module directly passed, qlint too, and in the full core every block went to slot 0.
"""
import io, json, re, shutil, subprocess, sys, tarfile
from pathlib import Path
R=Path(__file__).resolve().parents[2]; D=R/'build/conn'
def warn(ref):
    d=D/ref; shutil.rmtree(d,ignore_errors=True); d.mkdir(parents=True)
    t=subprocess.run(['git','-C',str(R),'archive',ref,'rtl','sim','tools'],capture_output=True,check=True).stdout
    tarfile.open(fileobj=io.BytesIO(t)).extractall(d)
    q=subprocess.run([sys.executable,'-c','import run,json;print(json.dumps([list(map(str,run.RTL)),list(map(str,run.SIM))]))'],cwd=d/'sim/pocket_ds',capture_output=True,text=True,check=True).stdout
    rtl,sim=json.loads(q.splitlines()[-1]); srcs=[str(d/'rtl'/f) for f in rtl]+[str(d/f) for f in sim]
    vl=d/'tools/verilator-locked'
    if not vl.exists(): vl=R/'tools/verilator-locked'
    cmd=[str(vl),'--lint-only','--timing','-Wno-fatal','-Wno-lint','-Wno-style','-Wwarn-PINMISSING','-Wwarn-UNDRIVEN','-Wwarn-IMPLICIT','--timescale','1ns/1ps','--top-module','tb_ds_pocket','+define+NODEBUG','+define+TB_PROBES','-I'+str(d/'rtl/pocket'),'-I'+str(d/'sim/pocket_ds'),*srcs]
    r=subprocess.run(cmd,capture_output=True,text=True); 
    if r.returncode or '%Error' in r.stderr: sys.exit(f'{ref}: lint failed: ' + r.stderr[-1500:])
    w=set()
    for l in (r.stdout+r.stderr).splitlines():
        m=re.match(r'%(Warning-(?:PINMISSING|UNDRIVEN|IMPLICIT)): (\S+?):\d+:\d+: (.*)',l)
        if m: w.add((m[1],Path(m[2]).name,m[3]))
    shutil.rmtree(d); return w
if len(sys.argv) < 3: sys.exit(__doc__)
base = warn(sys.argv[1]); print(sys.argv[1], len(base), 'warnings'); bad = 0
for r in sys.argv[2:]:
    n = warn(r) - base; bad += len(n); print('CONN', 'FAIL' if n else 'PASS', r)
    for x in sorted(n): print('  ', *x)
sys.exit(1 if bad else 0)
