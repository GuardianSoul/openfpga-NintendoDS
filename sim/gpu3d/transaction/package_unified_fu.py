"""Retain actual FU phase/data/feedback and ordinary-port proof, including failures."""
from pathlib import Path
import json,hashlib,tarfile,re,shutil,subprocess
R=Path(__file__).resolve().parents[3];O=R/'build/gxburst-dma/unified-fu-224';D=R/'docs/results/gx-public-driver-review-20261116/unified-fu-prototype'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def main():
 D.mkdir(exist_ok=True)
 for rel in json.loads((R/'build/gxburst-dma/matrix-scratch-220/sources.json').read_text()):assert (O/'control'/rel).read_bytes()==subprocess.check_output(['git','show','d011f5c01:'+rel],cwd=R),rel
 for rev in ['v1','v2','v3','v4','v5','engine']:
  f=json.loads((O/(rev+'-FROZEN.json')).read_text());snap=O/(rev+'-frozen-source')
  for p,h in f['files'].items():
   rel=Path(p).relative_to(R);assert sha(snap/rel)==h,(rev,rel)
   if rev in ['v5','engine']:assert sha(Path(p))==h,(rev,rel)
  b=json.loads((O/(rev+'-binary.json')).read_text());src=Path(b['path']) if 'path' in b else O/(rev+'-obj/Vtb_unified_fu');assert sha(src)==b['sha256'];dest=O/'executables'/rev/src.name;dest.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(src,dest);assert sha(dest)==b['sha256']
  # Preserve generated model inputs beside each actual executable before any cleanup.
  target=O/(rev+'-generated.tar.gz')
  with tarfile.open(target,'w:gz') as t:
   for p in src.parent.iterdir():
    if p.is_file() and p.suffix in ['.cpp','.h','.mk','.dat']:t.add(p,arcname=p.name,recursive=False)
 u=json.loads((O/'v5-results.json').read_text());e=json.loads((O/'engine-results.json').read_text());assert len(u)==6 and len(e)==4 and all(x['accepted'] for x in u+e)
 stage=json.loads((O/'stage-result.json').read_text());assert stage['PASS'] and stage['gross_new_bits_before_any_removal_credit']==1538
 text=(O/'v5-fault0.log').read_text();assert 'UFU_EDGE_PASS unsigned_clip_pairs=64' in text and text.count('UFU_LEDGER')==256
 assert 'all3=140' in text and 'peak9=7415' in text
 fields={k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',next(l for l in text.splitlines() if l.startswith('UFU_PASS ')))}
 ledger=[l for l in text.splitlines() if l.startswith('UFU_LEDGER')];assert any('clip=0000000000000000' not in l for l in ledger)
 (D/'phase-return-ledger.txt').write_text('\n'.join(ledger)+'\n')
 (D/'state-ledger.json').write_text(json.dumps(dict(FU_registers=stage['source_state_ledger'],total=2194,retained_semantic=656,gross_new=1538,gross_new_cap=2048,comparison_subset=dict(old_producer_feedback_correction_declared_bits=1696,new_FU_plus_retained_correction_declared_bits=2642,delta=946),limits='Declared source ledger only. DSP/register packing and whole-cone FF/ALM unknown; all remaining client/controller/memory costs retained.'),indent=2)+'\n')
 result=dict(PASS=True,scope='ONE defaultOFF complete three-client bounded prototype; no native/fullreplay/chipfit',control='Exactd011f5c01/2693 with originalmatrix_temp',unit=fields,actual_phase_return_samples=len(ledger),ordinary_port_gate=dict(cycleChecks=72854,readbacks=792,records=72,frames=6,reset_boundaries=6),reset_assertions='SYS E and middle M in actual-client and continuous-FU checks; deassert aligned SYS after held reset',faults={str(x['fault']):next(l for l in (O/('v5-fault'+str(x['fault'])+'.log')).read_text().splitlines() if 'Assertion failed' in l) for x in u if x['fault']},signed_unsigned_edges='64unsigned clip edge pairs accepted; signed32x16 boundary streams, full64 return checked, independent ratio oracle1213returns',pipeline='Five actual clk2x32x16 multipliers/shared5x64 add/sub;7feedbackbanks;2clipreturnparkingslots; ON localFUbranchesabsent, originalmatrix_temp retained',source_state=dict(total_FU=2194,retained_semantic=656,gross_new=1538,cap=2048),resource_limits='FU<=10DSP/whole<=12DSP,0newRAM,<=1200grossadapterALM and all SYS/halfcycle timing remain UNMEASURED; no savings credit',prototype_allocation_status='Root firstgate review required before ANY native/fullreplay/chipfit',failure_history='v1/v2 fixture held old real-client semantic feedback but independent stress reference had never run; v3 adds identical explicitZERO operations, not DUT correction. v4 adds actual sign-correction fault and boundary inputs; v5 observer-only phase sampling/count coverage. All sources/ELFs/logs retained.')
 (D/'result.json').write_text(json.dumps(result,indent=2)+'\n')
 files=[]
 for p in O.rglob('*'):
  if p.is_file() and not any(x.endswith('-obj') for x in p.relative_to(O).parts):files.append(p)
 files+=list((R/'sim/gpu3d/transaction/unified_fu').glob('*'))
 files += [R/'sim/gpu3d/transaction'/n for n in ['prepare_unified_fu.py','run_unified_fu.py','run_unified_engine_bound.py','check_unified_fu_stage.py','package_unified_fu.py']]
 files=[p for p in files if p.is_file()];archive=D/'evidence.tar.gz'
 with tarfile.open(archive,'w:gz') as t:
  for p in files:t.add(p,arcname=str(p.relative_to(R)),recursive=False)
 (D/'evidence-index.json').write_text(json.dumps(dict(archive_sha256=sha(archive),files={str(p.relative_to(R)):dict(sha256=sha(p),bytes=p.stat().st_size) for p in files}),indent=2)+'\n');print(json.dumps(dict(PASS=True,files=len(files),archive_bytes=archive.stat().st_size,unit=fields,state_gross_new=1538)))
if __name__=='__main__':main()
