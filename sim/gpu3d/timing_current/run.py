#!/usr/bin/env python3
"""Refresh raster line costs before selecting another capacity redesign.

Pinned production RTL; no emulated renderer as a timing oracle. DS comparison
uses the retained run24/44 fitted line-cost model, not native STA slack.
"""
import argparse
import importlib.util
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
BASE = '3720f29e5'
CARD = '3720f29e5'


def main(out):
    out.mkdir(parents=True, exist_ok=False)
    spec = importlib.util.spec_from_file_location('worker', ROOT/'sim/gpu3d/edge_span_service/runner.py')
    worker = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(worker)
    worker.STATUS = Path('/home/user/Git/NDS_Pocket/build/coordinator/units/RasterScheduledBanks.json')
    files = []
    for name in ['pkg', 'div4', 'ram', 'edge', 'front', 'fpass', 'raster']:
        path = 'rtl/gpu3d/gpu3d_' + name + '.sv'
        content = subprocess.check_output(['git', 'show', BASE+':'+path], cwd=ROOT)
        assert content == subprocess.check_output(['git', 'show', CARD+':'+path], cwd=ROOT), path
        target = out/Path(path).name
        target.write_bytes(content)
        files.append(target)
    # Explicit compact caller profile. Features match card; VYS placement
    # cannot affect ports/cadence. No cache/store/bus model is included here.
    profile = dict(QFE=0, AREA=0, VYS_M10K=0, LINSER=0, RECIP=1,
        FEAT_AA=0, FEAT_EDGE=0, FEAT_FOG=0, FEAT_ATEST=1,
        FEAT_TOON=0, FEAT_SHADOW=0, FEAT_LOWER=0,
        TXD=5, PXD=5, FPSKIP=1, TRU=1, TRUL=1, LLR=0, FPCLR=1,
        NXB=0, VREG=1, LOV=1, EDIV4=0, EDGE2=0, EP2=1, FDB=1,
        LB2=0, DSHARE=0, RMERGE=1, TOONR=1, TR3=1, SPO=0, SPO_SL=3,
        SPOG=0, SPOG_N=2)
    driver = (ROOT/'sim/gpu3d/tb_gpu3d.cpp').read_text().split('int main(')[0]
    driver += r'''
int main(int argc,char**argv) {
    Verilated::commandArgs(argc,argv);
    for(int i=1;i<argc;i++) {
        Scene sc;if(!load_scene(sc,argv[i]))return 2;
        sc.name=argv[i];auto r=render_rtl(sc,0,false,0x527a19);
        if(r.timeout||r.pixels!=49152)return 3;
        printf("TIMING_SCENE %s cycles=%llu spans=%llu pixels=%llu\n",argv[i],
            (unsigned long long)r.cycles,(unsigned long long)r.spans,(unsigned long long)r.pixels);
        for(int y=0;y<192;y++) {
            printf("TIMING_LINE %d",y);
            for(int p=0;p<8;p++)printf(" %llu",(unsigned long long)r.lph[y][p]);
            printf("\n");
        }
        fflush(stdout);
    }
    return 0;
}
'''
    (out/'driver.cpp').write_text(driver)
    golden = (ROOT/'sim/gpu3d/golden.cpp').read_text()
    derive = golden[golden.index('PolyDerived derive('):golden.index('\n}\nnamespace melonDS')]
    (out/'derive.cpp').write_text('#include "scene.h"\nnamespace g3d {\n'+derive+'\n}\n')
    files += [out/'driver.cpp', out/'derive.cpp', ROOT/'sim/gpu3d/scenes.cpp']
    (out/'scenes').mkdir()
    subprocess.run(['python3', str(ROOT/'sim/gpu3d/load3d_scn.py'), str(out/'scenes')], check=True)
    selected = ['lu_n192_s004.scn','lu_n096_s016.scn','lu_n032_s064.scn',
                'lu_n008_s256.scn','lu_n128_s004.scn']
    archive = ROOT/'tools/hwref/results/ds-20261025-run24-load3d3.tar.zst'
    # Preserve just the original CSV; no regenerated hardware evidence.
    ds_csv = subprocess.check_output(['tar', '--zstd', '-xOf', str(archive), './load3d.csv'])
    (out/'ds24.csv').write_bytes(ds_csv)
    inputs = [ROOT/'sim/gpu3d'/n for n in ['scene.h','tb_gpu3d.cpp','golden.cpp','load3d_scn.py']]
    binding = dict(source=BASE, card=CARD, unchanged_card_dependencies=True,
        profile=profile, sources={str(p):worker.sha(p) for p in files},
        harness_inputs={str(p):worker.sha(p) for p in inputs},
        scenes={n:worker.sha(out/'scenes'/n) for n in selected},
        DS_archive=str(archive.relative_to(ROOT)), DS_archive_sha256=worker.sha(archive),
        DS_model='2*(8.0*N+0.99*N*max(S,4)) core SYS cycles; runs24/44 R142/R240',
        limits='Untextured isolated raster with ready polygon stream; no CPU, geometry, store, texture-cache, bus, ring delivery or game-speed claim. DS cycles inferred from capture-fitted model, not directly sampled clocks.')
    worker.put(out/'binding.json', binding)
    command = ['build/tools/oss-cad-suite/bin/verilator',
        '--cc','--exe','--build','--assert','-j','2','--threads','1','-Wno-fatal',
        '-O1','--top-module','gpu3d_raster','--Mdir',out/'obj',
        '-CFLAGS','-std=c++20 -O1 -I'+str(ROOT/'sim/gpu3d')]
    command += ['-G'+k+'='+str(v) for k,v in profile.items()] + files
    rc, log = worker.worker(out,'build',command,build=True,growth=256*1024**2,seconds=900)
    assert rc == 0, log[-5000:]
    rc, log = worker.worker(out,'load3d',[out/'obj/Vgpu3d_raster',
        *(out/'scenes'/n for n in selected)],growth=16*1024**2,seconds=600)
    assert rc == 0, log[-5000:]
    rows=[]
    for line in log.splitlines():
        if line.startswith('TIMING_SCENE'):
            _, path, *fields = line.split()
            name = Path(path).name
            n,s = [int(a[1:]) for a in Path(name).stem.split('_')[1:]]
            row=dict(scene=name,N=n,S=s,DS_model_cycles=2*(8*n+.99*n*max(s,4)),
                totals=dict(x.split('=') for x in fields),per_line=[])
            rows.append(row)
        elif line.startswith('TIMING_LINE'):
            _, y, *values = line.split()
            row['per_line'].append(dict(y=int(y),phases=list(map(int,values))))
    assert len(rows)==len(selected)
    for row in rows:
        assert len(row['per_line'])==192
        # Exclude initial clear and final drain; retain exact every-line
        # counters too, instead of truncated eight-line phase means.
        samples=[sum(x['phases'][1:7]) for x in row['per_line'][8:184]]
        row.update(core_mean_cycles=sum(samples)/len(samples),
                   core_min_cycles=min(samples),core_max_cycles=max(samples),
                   ratio=(sum(samples)/len(samples))/row['DS_model_cycles'])
    worker.put(out/'result.json',dict(binding='binding.json',rows=rows))
    print(json.dumps([{k:v for k,v in r.items() if k!='per_line'} for r in rows],indent=2))


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--out',required=True,type=Path)
    main(p.parse_args().out.resolve())
