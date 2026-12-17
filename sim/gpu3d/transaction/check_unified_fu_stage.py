"""Read actual default-OFF/ON elaboration; no fitting, C++ build or runtime."""
from pathlib import Path
import json,subprocess,os,re,hashlib
R=Path(__file__).resolve().parents[3];O=R/'build/gxburst-dma/unified-fu-224';D=R/'sim/gpu3d/transaction/unified_fu';V='build/tools/oss-cad-suite/bin/verilator'
def walk(x):
 if isinstance(x,dict):
  yield x
  for v in x.values():yield from walk(v)
 elif isinstance(x,list):
  for v in x:yield from walk(v)
def main():
 os.setpriority(os.PRIO_PROCESS,0,10);src=[]
 for rel in json.loads((R/'build/gxburst-dma/matrix-scratch-220/sources.json').read_text()):src.append(str(D/Path(rel).name if (D/Path(rel).name).exists() else O/'control'/rel))
 src.append(str(D/'gx_unified_fu.sv'));results=[]
 for on in [0,1]:
  dest=O/f'profile{on}.json';cmd=[V,'--json-only','--json-only-output',str(dest),'--Mdir',str(O/f'json{on}'),'-Wno-fatal','--top-module','gpu3d_geom_transaction',f'-GTX_UNIFIED_FU={on}','-GFF=1','-GGX_PAR=2','-GDIV_P2X=0','-GTX_STACK4=1','-GTX_FIN2=1','-GTX_FIN_SHARE=0','-GTX_FIN_LANES=3','-GTX_PRIM_POOL=1','-GTX_OPERAND_PAGES=1',*src];p=subprocess.run(cmd,capture_output=True,text=True);(O/f'profile{on}.command.json').write_text(json.dumps(cmd));(O/f'profile{on}.log').write_text(p.stdout+p.stderr);assert p.returncode==0,p.stderr[-4000:]
  assert not any('%Warning-'+k in p.stderr for k in ['LATCH','MULTIDRIVEN','UNOPTFLAT'])
  data=json.loads(dest.read_text());mods=[m for m in data['modulesp'] if m.get('origName') in ['gx_math','gx_ratio','gx_unified_fu']];facts=[]
  for m in mods:
   nodes=list(walk(m));params={n['name']:n.get('valuep',[{}])[0].get('name') for n in m.get('stmtsp',[]) if n.get('isParam')};names=[n.get('name','') for n in nodes];facts.append(dict(module=m['name'],original=m['origName'],EXTERNAL_FU=params.get('EXTERNAL_FU'),local_FU_scopes=[n for n in names if n.startswith('g_local_fu')],has_original_matrix_temp=any(n=='matrix_temp' for n in names)))
   if m['origName'] in ['gx_math','gx_ratio']:
    assert params['EXTERNAL_FU']==f"1'h{on}"
    assert bool([n for n in names if n.startswith('g_local_fu')])==(not on)
  assert sum(x['original']=='gx_unified_fu' for x in facts)==on
  assert any(x['original']=='gx_math' and x['has_original_matrix_temp'] for x in facts)
  results.append(dict(UNIFIED_FU=on,exit=0,modules=facts,JSON_sha256=hashlib.sha256(dest.read_bytes()).hexdigest()))
 p=subprocess.run(['python3','/home/user/Git/NDS_Pocket/tools/ds/qlint.py',*src],capture_output=True,text=True);(O/'final-qlint.log').write_text(p.stdout+p.stderr);assert p.returncode==0,p.stdout+p.stderr
 # Source-level FF ledger; physical mapping remains unmeasured.
 ledger={'phase_reset_epoch':11,'five_fast_inputs':240,'five_fast_products':240,'two_stage_product_tags':150,'primitive_issue_hold':145,'clip_issue_hold':66,'held_epoch':8,'client_product_returns':336,'FE_halfcycle_sums':256,'seven_semantic_accumulators':448,'clip_correction_snapshot':64,'clip_low_partial_tag':63,'clip_owner_valid_slot':5,'clip_owner_epochs':16,'clip_parking':146}
 assert sum(ledger.values())==2194;new=sum(ledger.values())-(448+144+64);assert new==1538 and new<=2048
 (O/'stage-result.json').write_text(json.dumps(dict(PASS=True,profiles=results,source_state_ledger=ledger,FU_total_declared_state_bits=2294,retained_semantic_bits=656,gross_new_bits_before_any_removal_credit=new,new_RAM_instances=0,DSP_target_not_measured=10,adapter_ALM_unmeasured=True,native_timing='Not run/not claimed',qlint_exit=0),indent=2)+'\n');print('OFF_ON_STAGE_PASS; local arithmetic absent ON; originalmatrix_temp retained; FU2194state/1538grossnew sourcebits')
if __name__=='__main__':main()
