#!/usr/bin/env python3
"""The raster unit (gpu3d_raster, card profile) on the DS-limit loads: hwref lim3d v1 (N 4-px quads on lines 0-7)
and load3d v4 run 44's shapes (parallelograms, triangles); per-line clocks against the DS's run-24/44 model
2*(8.0 a polygon + 0.99 a pixel, under 4 px as 4; a sloped edge's partly covered pixel counted). Raster alone:
no geometry, store (its per-line slot limit), texture cache or ring. Usage: run_lim3d.py --out DIR [--source REF]"""
import argparse, json, subprocess
from pathlib import Path
ROOT = Path(__file__).resolve().parents[3]
PROFILE = dict(QFE=0, AREA=0, VYS_M10K=0, LINSER=0, RECIP=1, FEAT_AA=0, FEAT_EDGE=0, FEAT_FOG=0, FEAT_ATEST=1,
    FEAT_TOON=0, FEAT_SHADOW=0, FEAT_LOWER=0, TXD=5, PXD=5, FPSKIP=1, TRU=1, TRUL=1, LLR=0, FPCLR=1, NXB=0, VREG=1,
    LOV=1, EDIV4=0, EDGE2=0, EP2=1, FDB=1, LB2=0, DSHARE=0, RMERGE=1, TOONR=1, TR3=1, SPO=0, SPO_SL=3, SPOG=0, SPOG_N=2)
def ds_line(name, y):
    k, n, s = name.split('_'); n = int(n[1:]); s = int(s[1:4])
    if k == 'lim':
        return 2 * n * (8 + 0.99 * 4) if y < 8 else 0.0
    if k == 'par':
        return 2 * n * (8 + 0.99 * (s + 1))
    w = s * (y + 0.5) / 192
    return 2 * n * (16 + 0.99 * (max(w + 1, 4) + max(s - w + 1, 4)))
def main(out, src):
    out.mkdir(parents=True, exist_ok=False)
    files = []
    for name in ['pkg', 'div4', 'ram', 'edge', 'front', 'fpass', 'raster']:
        path = 'rtl/gpu3d/gpu3d_' + name + '.sv'
        t = out / Path(path).name; t.write_bytes(subprocess.check_output(['git', 'show', src + ':' + path], cwd=ROOT)); files.append(t)
    driver = (ROOT / 'sim/gpu3d/tb_gpu3d.cpp').read_text().split('int main(')[0] + r'''
int main(int argc,char**argv) {
    Verilated::commandArgs(argc,argv);
    for(int i=1;i<argc;i++) {
        Scene sc;if(!load_scene(sc,argv[i]))return 2;
        sc.name=argv[i];auto r=render_rtl(sc,0,false,0x527a19);
        if(r.timeout)return 3;
        printf("TIMING_SCENE %s cycles=%llu spans=%llu pixels=%llu\n",argv[i],(unsigned long long)r.cycles,(unsigned long long)r.spans,(unsigned long long)r.pixels);
        for(int y=0;y<192;y++){printf("TIMING_LINE %d",y);for(int p=0;p<8;p++)printf(" %llu",(unsigned long long)r.lph[y][p]);printf("\n");}
        fflush(stdout);
    }
    return 0;
}
'''
    (out / 'driver.cpp').write_text(driver)
    golden = (ROOT / 'sim/gpu3d/golden.cpp').read_text()
    derive = golden[golden.index('PolyDerived derive('):golden.index('\n}\nnamespace melonDS')]
    (out / 'derive.cpp').write_text('#include "scene.h"\nnamespace g3d {\n' + derive + '\n}\n')
    files += [out / 'driver.cpp', out / 'derive.cpp', ROOT / 'sim/gpu3d/scenes.cpp']
    subprocess.run(['python3', str(ROOT / 'sim/gpu3d/lim3d_scn.py'), str(out / 'scenes')], check=True)
    cmd = ['build/tools/oss-cad-suite/bin/verilator', '--cc', '--exe', '--build', '--assert', '-j', '2',
           '--threads', '1', '-Wno-fatal', '-O1', '--top-module', 'gpu3d_raster', '--Mdir', str(out / 'obj'),
           '-CFLAGS', '-std=c++20 -O1 -I' + str(ROOT / 'sim/gpu3d')] + ['-G%s=%s' % kv for kv in PROFILE.items()] + [str(f) for f in files]
    subprocess.run(cmd, check=True, stdout=open(out / 'build.log', 'w'), stderr=subprocess.STDOUT)
    scenes = sorted((out / 'scenes').glob('*.scn'))
    log = subprocess.run([str(out / 'obj/Vgpu3d_raster')] + [str(s) for s in scenes], capture_output=True, text=True, timeout=3000).stdout
    (out / 'run.log').write_text(log)
    rows = []; row = None
    for line in log.splitlines():
        if line.startswith('TIMING_SCENE'):
            _, p, *f = line.split(); row = dict(scene=Path(p).stem, totals=dict(x.split('=') for x in f), per_line=[]); rows.append(row)
        elif line.startswith('TIMING_LINE'):
            _, y, *v = line.split(); row['per_line'].append(dict(y=int(y), phases=list(map(int, v))))
    for r in rows:
        ys = range(0, 8) if r['scene'].startswith('lim') else range(8, 184)
        core = [sum(r['per_line'][y]['phases'][1:7]) for y in ys]; ds = [ds_line(r['scene'], y) for y in ys]
        r.update(lines=f'{ys.start}-{ys.stop - 1}', core_mean=sum(core) / len(core), core_max=max(core), ds_mean=sum(ds) / len(ds),
                 ratio=(sum(core) / len(core)) / (sum(ds) / len(ds)), phase_means=[sum(r['per_line'][y]['phases'][p] for y in ys) / len(ys) for p in range(8)])
        del r['per_line']
    (out / 'result.json').write_text(json.dumps(dict(source=src, profile=PROFILE, rows=rows), indent=1))
    for r in rows:
        print(f"{r['scene']:22s} lines {r['lines']:7s} core {r['core_mean']:9.0f} (max {r['core_max']:6d})  DS {r['ds_mean']:9.0f}  x{r['ratio']:.2f}  phases {[round(x) for x in r['phase_means']]}")
if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__); p.add_argument('--out', required=True, type=Path); p.add_argument('--source', default='claude/rc14')
    a = p.parse_args(); main(a.out, a.source)
