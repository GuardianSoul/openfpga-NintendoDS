#!/usr/bin/env python3
"""The 3D unit's block fit at the card's settings: writes scripts/fit_extra/gpu3d-raster.{par,virt}.

  tools/fit/gpu3d_block.py [CORE_PARAM=VALUE ...]     (core_top_ds parameters, e.g. G3D_SPO=1)

nds_gpu3d's parameters are read from Verilator's elaboration of the Pocket top, so they are the ones the chip gets.
Commit the two files, then queue TARGET=gpu3d-raster CLOCK_NS=14.9 at that commit.
"""
import json, os, re, subprocess, sys, tempfile
from pathlib import Path
R = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(R / 'sim/pocket_ds'))
args, sys.argv = sys.argv[1:], ['x']
import run
vl = os.environ.get('VERILATOR', str(Path.cwd() / 'build/tools/oss-cad-suite/bin/verilator'))
src = [str(R / 'rtl' / f) for f in run.RTL] + [str(R / f) for f in run.SIM]
with tempfile.TemporaryDirectory() as d:
    cmd = [vl, '--json-only', '--json-only-output', d + '/t.json', '--json-only-meta-output', d + '/m.json', '--Mdir', d,
           '--timing', '-Wno-fatal', '--timescale', '1ns/1ps', '--top-module', 'tb_ds_pocket', '+define+NODEBUG',
           '+define+IMPORT', '+define+TB_PROBES',
           '+define+TB_CORE_PARAMS=' + ''.join(', .%s(%s)' % tuple(a.split('=')) for a in args),
           '-I' + str(R / 'rtl/pocket'), '-I' + str(R / 'sim/pocket_ds'), *src]
    p = subprocess.run(cmd, capture_output=True, text=True)
    if p.returncode: sys.exit(p.stderr[-3000:])
    t = json.load(open(d + '/t.json'))
mods = [m for m in t['modulesp'] if m.get('origName', m['name']) == 'nds_gpu3d' or re.match(r'nds_gpu3d(__pi\w+)?$', m['name'])]
if len(mods) != 1: sys.exit(f'{len(mods)} nds_gpu3d instances')
par, ports = [], []
for s in mods[0]['stmtsp']:
    if s.get('type') != 'VAR': continue
    if s.get('varType') == 'GPARAM':
        v = s['valuep']; v = v[0] if isinstance(v, list) else v
        n = re.fullmatch(r"\d+'s?h([0-9a-f]+)", v['name'])
        if not n: sys.exit(f"parameter {s['name']}: {v['name']}")
        par.append(f"{s['name']}={int(n[1], 16)}")
    elif s.get('direction') in ('INPUT', 'OUTPUT') and s['name'] not in ('clk', 'clk_2x'):
        ports.append(s['name'])
if len(par) < 50 or len(ports) < 50: sys.exit(f'{len(par)} parameters, {len(ports)} ports')
o = R / 'scripts/fit_extra'
(o / 'gpu3d-raster.par').write_text('\n'.join(par) + '\n')
(o / 'gpu3d-raster.virt').write_text(''.join(f'{p}\n{p}[*]\n' for p in ports))
print(len(par), 'parameters,', len(ports), 'ports')
