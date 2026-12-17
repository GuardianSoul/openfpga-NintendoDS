"""Read-only selective two-owner source/overlap/fault/reset/endpoint verification."""
from pathlib import Path
import json,hashlib,tarfile,re,csv,collections,io
R=Path(__file__).resolve().parents[3];O=R/'docs/results/gx-public-driver-review-20261116/two-owner-compute'
def main():
 h=lambda b:hashlib.sha256(b).hexdigest();idx=json.loads((O/'evidence-index.json').read_text());p=O/'evidence.tar.gz';assert h(p.read_bytes())==idx['archive_sha256']
 with tarfile.open(p) as t:data={m.name:t.extractfile(m).read() for m in t.getmembers()}
 assert set(data)==set(idx['files'])
 for n,v in idx['files'].items():assert h(data[n])==v['sha256'] and len(data[n])==v['bytes'],n
 j=lambda n:json.loads(data[n]);m=j('two-owner-source-03/manifest.json')
 for row in m['files']:
  n=row['path'];a=data['two-owner-source-03/source/'+n];assert h(a)==row['sha256'];assert a==data['two-owner-reset-source-01/source/'+n]==data['public-two-owner-review-01/geometry/'+n]
 first=j('two-owner-bounded-run-01/results.json');assert all(r['cull_divide_overlap']==0 for r in first)
 rows=j('two-owner-bounded-run-03/results.json');assert sum(r['cull_divide_overlap'] for r in rows)>0
 for r in rows:
  assert r['exit']==0 and 'differ=0' in r['result']
  if r['fixture']!='cross-config':assert data['two-owner-bounded-run-03/normal-'+r['fixture']+'.records']==data['controls/'+r['fixture']+'.records']
 live=j('two-owner-live-config-01/result.json');assert live['PASS'] and live['overlap']>0 and live['crossconfig']>0 and h(data['ELFs/normal'])==live['ELF_sha256']
 for r in j('two-owner-faults-01/results.json'):assert r['caught'] and r['exit']!=0
 resets=j('two-owner-reset-run-01/results.json');assert [r['goal'] for r in resets]==[301,302,303,304]
 for r in resets:assert r['exit']==0 and r['reset_hit'];assert data[f"two-owner-reset-run-01/{r['goal']}.records"]==data['controls/pair-sensitive.records']
 tm=j('two-owner-traces-run-02/manifest.json');assert h(data['ELFs/normal'])==tm['elf_sha256']
 for r in j('two-owner-traces-run-02/results.json'):assert r['exit']==0 and 'differ=0' in r['result'];assert data['two-owner-traces-run-02/'+r['name']+'.records']==data['controls/'+r['name']+'.records']
 for row in tm['runs']:assert row['command']==j('two-owner-traces-run-02/'+row['name']+'.command.json')
 actual_complete='two-owner-laptop-capsule-01/evidence/analysis.json' in data
 if actual_complete:
  assert data['two-owner-laptop-capsule-01/evidence/observed.records']==data['actual-control/runs/kh6011/observed.records']
  def sem(b):
   out=collections.defaultdict(list)
   for r in csv.reader(io.StringIO(b.decode())):out[r[0]].append(r[2:] if r[0] in ['W','R','U'] else r[2:5] if r[0]=='P' else r[2:4])
   return dict(out)
  assert sem(data['two-owner-laptop-capsule-01/evidence/observed.events.csv'])==sem(data['actual-control/runs/kh6011/observed.events.csv'])
  fields=lambda b,p:{k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',next(x for x in b.decode().splitlines() if x.startswith(p)))};a=j('two-owner-laptop-capsule-01/evidence/analysis.json');ce=fields(data['two-owner-laptop-capsule-01/evidence/KH6011.log'],'EXEC_ENDPOINTS ');be=fields(data['actual-control/KH6011.log'],'EXEC_ENDPOINTS ')
  for n,v in a['absolute_delta_SYS'].items():assert v==(fields(data['two-owner-laptop-capsule-01/evidence/KH6011.log'],'EXEC_PASS ')['final']-fields(data['actual-control/KH6011.log'],'EXEC_PASS ')['final'] if n=='final' else ce[n]-be[n] if ce[n] and be[n] else None)
  assert a['fallback_eligibility']==fields(data['two-owner-laptop-capsule-01/evidence/KH6011.log'],'CO_SERVICE ')
 else:
  a=j('two-owner-actual-01/interrupted-analysis.json');assert not a['PASS'] and a['terminal']=='INTERRUPTED_DISK_RESERVE';assert j('two-owner-actual-01/KH6011-result.json')['exit']==-15;assert j('two-owner-actual-01/stopped-owned-PIDs.json')['reason']=='Disk low during own allocated task';assert h(data['two-owner-actual-01/runs/kh6011/observed.records'])==a['partial_records_sha256'];assert a['partial_primary'].encode() in data['two-owner-actual-01/KH6011.log']
 if 'two-owner-laptop-capsule-01/evidence/result.json' in data:
  cm=j('two-owner-laptop-capsule-01/capsule.json');rr=j('two-owner-laptop-capsule-01/evidence/result.json');ad=j('two-owner-laptop-capsule-01/evidence/admission.json');assert rr['exit']==0 and rr['EXEC_PASS'] and rr['protected_hashes_after']==ad['protected'];assert rr['ELF_sha256']==cm['ELF_sha256']==h(data['ELFs/actual']);assert rr['host']=='zero-laptop'
  for row in cm['inputs']:
   assert idx['omitted_private_inputs_hash_only']['two-owner-laptop-capsule-01/'+row['rel']]['sha256']==row['sha256'];original='public-two-owner-review-01/'+row['original'].split('/public-two-owner-review-01/',1)[1];assert idx['omitted_private_inputs_hash_only'][original]['sha256']==row['sha256']
 intr=j('two-owner-actual-01/interrupted-analysis.json');assert not intr['PASS'] and intr['terminal']=='INTERRUPTED_DISK_RESERVE';assert j('two-owner-actual-01/KH6011-result.json')['exit']==-15;assert h(data['two-owner-actual-01/runs/kh6011/observed.records'])==intr['partial_records_sha256']
 if 'two-owner-laptop-capsule-01/remote-cleanup.json' in data:assert j('two-owner-laptop-capsule-01/remote-cleanup.json')['protected_hashes_verified']
 for n in ['first-late-yield','normal','owner','epoch','aggregate','reset','actual']:assert data['ELFs/'+n][:4]==b'\x7fELF'
 print(json.dumps({'PASS':True,'files':len(data),'ELFs':7,'model_executions':0,'actual_gate_complete':actual_complete,'actual_absolute_deltas':a.get('absolute_delta_SYS'),'fallback':a.get('fallback_eligibility')}))
if __name__=='__main__':main()
