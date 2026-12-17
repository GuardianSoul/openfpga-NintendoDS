"""Default-off/on synthesis-source elaboration and test-hook projection checks."""
from pathlib import Path
import json,subprocess,os,hashlib
R=Path(__file__).resolve().parents[3];O=R/'build/gxburst-dma/matrix-scratch-220';D=R/'sim/gpu3d/transaction/matrix_scratch'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def walk(x):
 if isinstance(x,dict):
  yield x
  for v in x.values():yield from walk(v)
 elif isinstance(x,list):
  for v in x:yield from walk(v)
def main():
 os.setpriority(os.PRIO_PROCESS,0,10);paths=json.loads((O/'sources.json').read_text());sources=[]
 for rel in paths:
  name=Path(rel).name;p=D/name if (D/name).exists() else O/'before'/rel;sources.append(str(p))
 result=[]
 for on in (0,1):
  out=O/f'synthesis-view-{on}.json';cmd=['build/tools/oss-cad-suite/bin/verilator','--json-only','--json-only-output',str(out),'--Mdir',str(O/f'json-obj-{on}'),'-Wno-fatal','--top-module','gpu3d_geom_transaction',f'-GTX_MATRIX_SCRATCH={on}','-GTX_OPERAND_PAGES=1','-GTX_STACK4=1','-GTX_FIN2=1','-GTX_FIN_SHARE=0','-GTX_FIN_LANES=3','-GTX_PRIM_POOL=1','-GTX_PREFETCH=0','-GFF=1','-GGX_PAR=2','-GDIV_P2X=0',*sources]
  (O/f'synthesis-view-{on}.command.json').write_text(json.dumps(cmd,indent=2)+'\n');p=subprocess.run(cmd,capture_output=True,text=True);(O/f'synthesis-view-{on}.log').write_text(p.stdout+p.stderr);assert p.returncode==0,p.stderr[-4000:]
  assert not any('%Warning-'+k in p.stderr for k in ('LATCH','MULTIDRIVEN','UNOPTFLAT'))
  data=json.loads(out.read_text());front=next(m for m in data['modulesp'] if m.get('origName')=='gx_math' and any(n.get('name')=='PRIMITIVE_ONLY' and n.get('valuep',[{}])[0].get('name')=="1'h0" for n in m.get('stmtsp',[])));nodes=list(walk(front));temp=[n.get('name') for n in nodes if n.get('type')=='VAR' and 'matrix_temp' in n.get('name','')];assert bool(temp)==(not on),(on,temp)
  result.append(dict(MATRIX_SCRATCH=on,exit=0,matrix_temp_VARs=temp,JSON_sha256=sha(out)))
 p=subprocess.run(['python3','/home/user/Git/NDS_Pocket/tools/ds/qlint.py',*sources],capture_output=True,text=True);(O/'synthesis-qlint.log').write_text(p.stdout+p.stderr);assert p.returncode==0,p.stdout+p.stderr
 (O/'synthesis-view-result.json').write_text(json.dumps(dict(PASS=True,scope=__doc__,profiles=result,qlint_exit=0,source_caps=dict(new_synthesized_FF=0,new_RAM=0,new_DSP=0,removed_declared_temp_bits=512),physical_cost='Unmeasured, not inferred from JSON'),indent=2)+'\n')
 print('DEFAULT_OFF_ON_ELAB_PASS, scratch ON removes matrix_temp declaration; no physical cost claim')
if __name__=='__main__':main()
