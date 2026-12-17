"""Verify frozen acceptance bytes/controls, no model/ELF execution."""
from pathlib import Path
import json,hashlib,tarfile,tempfile,importlib.util,argparse,re
R=Path(__file__).resolve().parents[3]
def sha(data):return hashlib.sha256(data).hexdigest()
def archive(directory):
 idx=json.loads((directory/'evidence-index.json').read_text());assert sha((directory/'evidence.tar.gz').read_bytes())==idx['archive_sha256'];data={}
 with tarfile.open(directory/'evidence.tar.gz') as t:
  members=t.getmembers();assert len(members)==len(idx['files']) and {m.name for m in members}==set(idx['files'])
  for m in members:
   p=Path(m.name);assert m.isfile() and not p.is_absolute() and '..' not in p.parts and 'private' not in p.parts
   b=t.extractfile(m).read();want=idx['files'][m.name];assert len(b)==want['bytes'] and sha(b)==want['sha256'];data[m.name]=b
 return data,idx

def main(directory,control):
 data,idx=archive(directory);base,_=archive(control)
 for label in ['actual-source','whole-source']:
  frozen=json.loads(data[label+'/FROZEN.json'])['files']
  for n,h in frozen.items():
   key=label+'/'+n
   if 'private' in Path(n).parts:assert idx['omitted_private_inputs'][key]['sha256']==h and key not in data
   else:assert sha(data[key])==h,key
 for label,n in [('actual-run','Vtb_gx_main_executable'),('whole-run','Vgpu3d_geom_transaction')]:assert sha(data[label+'/obj/'+n])==json.loads(data[label+'/binary.json'])['sha256']
 whole=json.loads(data['whole-source/manifest.json'])
 for row in whole['source_files']:
  rel=row['path'];assert data['whole-source/source/'+rel]==data['actual-source/geometry/'+rel]
 actual=json.loads(data['actual-run/analysis.json']);assert actual['PASS'] and all(x in [0,None] for x in actual['delta_SYS_operandpages_minus_d56'].values())
 assert data['actual-run/runs/kh6011/observed.records']==base['actual-run/runs/kh6011/observed.records']
 source=json.loads(data['whole-source/manifest.json']);results=json.loads(data['whole-run/results.json']);assert len(results)==4
 for r,p in zip(results,source['proposed_runs']):
  assert r['name']==p['name'] and r['exit']==0 and sha(data['whole-run/'+r['name']+'.records'])==p['control']['sha256']
  assert r['result']==p['control']['result'] and re.search(r'\bdiffer=0\b',r['result']) and json.loads(data['whole-run/'+r['name']+'.exit.json'])['exit']==0
 combined=json.loads(data['whole-run/combined-analysis.json']);assert sum(x['fields']['frames'] for x in combined['complete'])==106 and sum(x['observable_records'] for x in combined['complete'])==621840
 with tempfile.TemporaryDirectory(prefix='gxop-accept-verify-') as tmp:
  t=Path(tmp)
  def put(n,b):p=t/n;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(b)
  for n,b in data.items():
   if n.startswith(('actual-source/','helpers/')) or n in ['actual-run/KH6011.log','actual-run/KH6011-result.json','actual-run/runs/kh6011/observed.records','actual-run/runs/kh6011/observed.events.csv']:put(n,b)
  for n in ['KH6011.log','runs/kh6011/observed.records','runs/kh6011/observed.events.csv']:put('control/'+n,base['actual-run/'+n])
  spec=importlib.util.spec_from_file_location('archivedopactual',t/'helpers/analyze_public_operand_pages.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);m.RUN=t/'actual-run';m.BASE=t/'control';m.SOURCE=t/'actual-source';omitted={n[len('actual-source/'):]:v for n,v in idx['omitted_private_inputs'].items() if n.startswith('actual-source/')};m.main(omitted);assert json.loads((t/'actual-run/analysis.json').read_text())==actual
 assert json.loads((directory/'analysis.json').read_text())==combined
 result={'PASS':True,'archive_files':len(data),'private_payloads_omitted':len(idx['omitted_private_inputs']),'actual_public':276865,'actual_internal':364901,'complete_flushes':106,'observable_records':621840,'model_or_ELF_executions':0};(directory/'verification.json').write_text(json.dumps(result,indent=2)+'\n');print(json.dumps(result))
if __name__=='__main__':
 p=argparse.ArgumentParser();p.add_argument('--current',type=Path,default=R/'docs/results/gx-public-driver-review-20261116/operand-pages-acceptance');p.add_argument('--control',type=Path,default=R/'docs/results/gx-public-driver-review-20261116/primitivepool-acceptance');a=p.parse_args();main(a.current,a.control)
