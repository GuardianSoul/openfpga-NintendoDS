"""Preserve exact pre-storage exclusion, frozen prototype, raw gates and executables."""
from pathlib import Path
import json,hashlib,tarfile,shutil
R=Path(__file__).resolve().parents[3];O=R/'build/gxburst-dma/matrix-scratch-220';D=R/'docs/results/gx-public-driver-review-20261116/matrix-scratch-prototype'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def main():
 D.mkdir(exist_ok=True);E=O/'exclusion-frozen';f=json.loads((O/'before-storage-FROZEN.json').read_text())
 for rel,h in f['files'].items():
  data=(O/rel).read_bytes()
  if rel.startswith('candidate/') and Path(rel).name in ['gx_math.sv','gx_transaction_eng.sv','gpu3d_geom_transaction.sv']:
   data=(O/'before'/Path(rel).relative_to('candidate')).read_bytes()
   if rel.endswith('gx_transaction_eng.sv'):data=data.replace(b'.vec_rd_en(light_busy)',b'.vec_rd_en(light_busy || (tb_matrix_scratch.fault==1 && math.state==math.MCOMMIT && math.opcode==8))')
  if rel=='tb_matrix_scratch.sv':data=data.replace(b'.TX_MATRIX_SCRATCH(1),',b'')
  assert hashlib.sha256(data).hexdigest()==h,rel
  p=E/rel;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(data)
 # Prove every frozen prototype input remains unchanged after all runtime gates.
 pf=json.loads((O/'prototype-FROZEN.json').read_text())
 for rel,h in pf['files'].items():assert sha(O/rel)==h,rel
 for rel,h in pf['production_files'].items():assert sha(R/rel)==h,rel
 for stage,count in [('exclusion',5),('prototype-v2',9)]:
  rows=json.loads((O/(stage+'-results.json')).read_text());assert len(rows)==count and all(x['accepted'] for x in rows)
  for case in ['normal','mode3','fences','finite-mixed']:
   assert (O/('exclusion-'+case+'.log')).read_bytes()==(O/('prototype-v2-'+case+'.log')).read_bytes(),case
 assert json.loads((O/'synthesis-view-result.json').read_text())['PASS']
 files=[]
 for p in O.rglob('*'):
  if not p.is_file():continue
  if any(x.endswith('-obj') for x in p.relative_to(O).parts):
   if p.name!='Vtb_matrix_scratch':continue
  if p.suffix in ['.json','.log','.sv','.cpp','.bin'] or p.name=='Vtb_matrix_scratch':files.append(p)
 files+=list((R/'sim/gpu3d/transaction/matrix_scratch').glob('*.sv'))
 files+=[R/'sim/gpu3d/transaction'/n for n in ['prepare_matrix_scratch.py','implement_matrix_scratch.py','run_matrix_scratch.py','check_matrix_scratch_stage.py','package_matrix_scratch.py']]
 archive=D/'evidence.tar.gz'
 with tarfile.open(archive,'w:gz') as t:
  for p in files:t.add(p,arcname=str(p.relative_to(R)),recursive=False)
 index={str(p.relative_to(R)):dict(sha256=sha(p),bytes=p.stat().st_size) for p in files}
 (D/'evidence-index.json').write_text(json.dumps(dict(archive_sha256=sha(archive),files=index),indent=2)+'\n')
 result=dict(PASS=True,scope='Bounded integrated source/observable/fault qualification; no native area/timing or complete game claim',control='Exact d011f5c01 source = native2693 source403ffffcb for15RTL files',profile='STACK4/FIN2/SHARE0/LANES3/PRIM_POOL1/OPERAND_PAGES1/PREFETCH0; bounded test SPILL32/AW12/SP_SIM1 differs native512/AW16/SP_SIM0',positive_logs_byte_identical=True,primary=dict(cycleChecks=47446,readbacks=664,records=4,frames=2,lease_clocks=165,lastDSAVE=35,commit_clocks=130,texture2_lighting_clocks=300,mode2_leases=13,coefficient_lane_writes=2248,reset_boundaries=list(range(1,7))),aggregate=dict(cycleChecks=72854,readbacks=792,records=72,frames=6),caught_actual_faults=['vec_rd_en overlap atcommit','scratchrow permutation','staleBreturn','premature live write','wrong mode2destination'],source_caps=dict(new_synthesized_state_bits=0,new_RAM=0,new_DSP=0,removed_declared_temp_bits=512),area_savings=None,native_timing=None,remaining='Root ONE same-profile nativeblock fit allocation/cost disposition, no chipfit or heavy replay',source_frozen_verified_after=True,exclusion_frozen_reconstructed_and_hash_verified=True,archive_files=len(files),archive_bytes=archive.stat().st_size)
 (D/'result.json').write_text(json.dumps(result,indent=2)+'\n');print(json.dumps(result))
if __name__=='__main__':main()
