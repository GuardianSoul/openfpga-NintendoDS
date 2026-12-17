"""Read-only archive/source/semantic/actual endpoint verification, no model executions."""
from pathlib import Path
import json,hashlib,tarfile,csv,io,re,collections
R=Path(__file__).resolve().parents[3];O=R/'docs/results/gx-public-driver-review-20261116/retire2-prototype'
def main():
 h=lambda b:hashlib.sha256(b).hexdigest();idx=json.loads((O/'evidence-index.json').read_text());p=O/'evidence.tar.gz';assert h(p.read_bytes())==idx['archive_sha256']
 with tarfile.open(p) as t:data={m.name:t.extractfile(m).read() for m in t.getmembers()}
 assert set(data)==set(idx['files'])
 for n,v in idx['files'].items():assert h(data[n])==v['sha256'] and len(data[n])==v['bytes'],n
 j=lambda n:json.loads(data[n]);m=j('retire2-source-01/manifest.json')
 for row in m['files']:
  n=row['path'];a=data['retire2-source-01/source/'+n];assert h(a)==row['sha256'];assert a==data['retire2-reset-source-01/source/'+n]==data['public-retire2-review-02/geometry/'+n]
 bounded=j('retire2-bounded-run-01/results.json');assert len(bounded)==8 and sum(r['compute_output_overlap'] for r in bounded if r['variant']=='normal')>0
 for r in bounded:
  if r['variant']=='normal':assert r['exit']==0 and 'differ=0' in r['result'];assert data['retire2-bounded-run-01/normal-'+r['fixture']+'.records']==data['controls/'+r['fixture']+'.records']
  else:assert r['caught'] and r['exit']!=0
 for r in j('retire2-reset-run-01/results.json'):
  assert r['exit']==0 and r['reset_hit'] and f"RESET_PASS actual_phase={r['goal']} ".encode() in data[f"retire2-reset-run-01/{r['goal']}.log"];assert data[f"retire2-reset-run-01/{r['goal']}.records"]==data['controls/pair-sensitive.records']
 for r in j('retire2-traces-run-01/results.json'):assert r['exit']==0 and 'differ=0' in r['result'];assert data['retire2-traces-run-01/'+r['name']+'.records']==data['controls/'+r['name']+'.records']
 assert data['retire2-actual-01/runs/kh6011/observed.records']==data['actual-control/runs/kh6011/observed.records']
 def sem(b):
  out=collections.defaultdict(list)
  for r in csv.reader(io.StringIO(b.decode())):out[r[0]].append(r[2:] if r[0] in ['W','R','U'] else r[2:5] if r[0]=='P' else r[2:4])
  return dict(out)
 assert sem(data['retire2-actual-01/runs/kh6011/observed.events.csv'])==sem(data['actual-control/runs/kh6011/observed.events.csv'])
 tm=j('retire2-traces-run-01/manifest.json');assert h(data['retire2-traces-run-01/manifest.original.json'])==tm['original_manifest_sha256'];assert h(data['ELFs/normal'])==tm['elf_sha256']
 for row in tm['runs']:assert row['command']==j('retire2-traces-run-01/'+row['name']+'.command.json') and row['command'][0]==tm['elf']
 a=j('retire2-actual-01/analysis.json');assert a['PASS'];fields=lambda b:{k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',next(x for x in b.decode().splitlines() if x.startswith('EXEC_ENDPOINTS ')))};ce=fields(data['retire2-actual-01/KH6011.log']);be=fields(data['actual-control/KH6011.log'])
 for n,v in a['absolute_delta_SYS'].items():
  if n!='final':assert v==(ce[n]-be[n] if ce[n] and be[n] else None)
 pf=lambda b:{k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',next(x for x in b.decode().splitlines() if x.startswith('EXEC_PASS ')))}
 assert a['absolute_delta_SYS']['final']==pf(data['retire2-actual-01/KH6011.log'])['final']-pf(data['actual-control/KH6011.log'])['final']
 for n in ['normal','owner','recycle','key','reset','actual']:assert data['ELFs/'+n][:4]==b'\x7fELF'
 print(json.dumps({'PASS':True,'files':len(data),'ELFs':6,'model_executions':0,'actual_absolute_deltas':a['absolute_delta_SYS']}))
if __name__=='__main__':main()
