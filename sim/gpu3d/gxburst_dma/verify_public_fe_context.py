"""Read-only verify ONEactual/native-rejected packet; no ELF/model execution."""
from pathlib import Path
import json,sys,tempfile,importlib.util,hashlib
R=Path(__file__).resolve().parents[3];sys.path.insert(0,str(R/'sim/gpu3d/transaction'))
from verify_operand_pages_acceptance import archive

def main():
 directory=R/'docs/results/gx-public-driver-review-20261116/fe-context-actual';data,idx=archive(directory);base,_=archive(R/'docs/results/gx-public-driver-review-20261116/operand-pages-acceptance')
 def sha(b):return hashlib.sha256(b).hexdigest()
 f=json.loads(data['source/FROZEN.json'])['files']
 for n,h in f.items():
  if 'private' in Path(n).parts:assert idx['omitted_private_inputs']['source/'+n]['sha256']==h
  else:assert sha(data['source/'+n])==h
 assert sha(data['run/obj/Vtb_gx_main_executable'])==json.loads(data['run/binary.json'])['sha256']
 assert data['run/runs/kh6011/observed.records']==base['actual-run/runs/kh6011/observed.records']
 a=json.loads(data['run/analysis.json']);assert a['PASS'] and all(v in [0,None] for v in a['delta_SYS_fecontext_minus_d011'].values())
 with tempfile.TemporaryDirectory(prefix='feactual-verify-') as tmp:
  t=Path(tmp)
  def put(n,b):p=t/n;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(b)
  for n,b in data.items():
   if n.startswith(('source/','helpers/')) or n in ['run/KH6011.log','run/KH6011-result.json','run/runs/kh6011/observed.records','run/runs/kh6011/observed.events.csv']:put(n,b)
  for n in ['KH6011.log','runs/kh6011/observed.records','runs/kh6011/observed.events.csv']:put('control/'+n,base['actual-run/'+n])
  spec=importlib.util.spec_from_file_location('feactual',t/'helpers/analyze_public_fe_context.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);m.RUN=t/'run';m.BASE=t/'control';m.SOURCE=t/'source';omitted={n[len('source/'):]:v for n,v in idx['omitted_private_inputs'].items() if n.startswith('source/')};m.main(omitted);assert json.loads((t/'run/analysis.json').read_text())==a
 native=json.loads(data['native2695/native-result.json']);assert native['all_corner_setup_hold_pass'] and native['resources']['needed_ALM']==8657
 m10k=set()
 for row in native['resources']['RAM_rows']:
  if int(row['M10K blocks']):m10k.update(x.strip() for x in row['Location'].split(',') if x.strip())
 assert len(m10k)==44
 assert json.loads((directory/'analysis.json').read_text())==a
 print(json.dumps({'PASS':True,'archive_files':len(data),'unique_M10K':len(m10k),'physical_memory_gate':'FAIL retained','full4':'HOLD','model_executions':0}))
if __name__=='__main__':main()
