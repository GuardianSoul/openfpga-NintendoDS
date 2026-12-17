"""Freeze/recheck bounded FE context/domain observable proof and caught faults; no model run."""
from pathlib import Path
import json,hashlib,tarfile,gzip,io,re
R=Path(__file__).resolve().parents[3];O=R/'docs/results/gx-public-driver-review-20261116/fe-context-bounded'
PACKETS={'oracle':'fe-context-pin-01','syntax-failure':'fe-context-pair-01','old-domain-checker-failure':'fe-context-pair-02','checker-failure':'fe-context-pair-03','reset-fixture-failure':'fe-context-pair-04','positive':'fe-context-pair-05','texture-alias':'fe-context-alias-01','vertex-release':'fe-context-vertex-01','light-release':'fe-context-light-01','domain':'fe-context-domain-01','prefetch':'fe-context-803-01'}
def sha(b):return hashlib.sha256(b).hexdigest()
def examine(data):
 for label in PACKETS:
  frozen=json.loads(data[label+'/FROZEN.json'])['files']
  for n,h in frozen.items():assert sha(data[label+'/'+n])==h,(label,n)
  if label=='oracle':continue
  if label in ['syntax-failure','old-domain-checker-failure','checker-failure','reset-fixture-failure']:continue
  manifest=json.loads(data[label+'/manifest.json'])
  assert manifest['oracle']==sha(data['oracle/FROZEN.json'])
  for n,h in manifest['files'].items():assert sha(data[label+'/'+n])==h
  for n in json.loads(data['oracle/FROZEN.json'])['files']:
   if n.startswith('control/'):
    rel=n[len('control/'):];assert data[label+'/candidate/'+rel]==data['positive/candidate/'+rel],(label,rel)
  for name in ['gx_math','gx_transaction_eng','gpu3d_geom_transaction']:
   text=data[label+'/'+name+'_d011.sv'].decode()
   text=text.replace('module gpu3d_geom_d011 #(','module gpu3d_geom_transaction #(').replace('gx_transaction_eng_d011 #(','gx_transaction_eng #(').replace('gx_math_d011 #(','gx_math #(')
   assert text.encode()==data['oracle/control/sim/gpu3d/transaction/'+name+'.sv']
  for v in manifest['variants']:
   binary=json.loads(data[label+'/'+v['name']+'.binary.json']);assert sha(data[label+'/'+v['name']+'/Vtb_fe_context'])==binary['sha256']
   assert json.loads(data[label+'/'+v['name']+'-build.exit.json'])['exit']==0
  assert json.loads(data[label+'/qlint.exit.json'])['exit']==0
  result=json.loads(data[label+'/results.json'])
  for x in result:
   assert data[label+'/'+x['name']+'-'+x['fixture']+'.log'].decode()==x['output']
   if label in ['positive','prefetch']:assert x['exit']==0 and 'PAIR_PASS' in x['output']
   else:assert x['exit']!=0 and 'FE_CONTEXT' in x['output']
 positive=json.loads(data['positive/results.json']);assert len(positive)==6
 assert positive[0]['output'].count('FE_CONTEXT_RESET_PASS owned_boundary=')==3
 total={k:0 for k in ['frames','clocks','cycleChecks','records','readbacks']}
 for x in positive:
  fields={k:int(v) for k,v in re.findall(r'(frames|clocks|cycleChecks|records|readbacks)=(\d+)',x['output'])}
  for k in total:total[k]+=fields[k]
 prefetch=json.loads(data['prefetch/results.json']);assert len(prefetch)==7
 assert prefetch[-1]['fixture']=='lifetime.bin'
 assert any(int(x)>0 for row in prefetch for x in re.findall(r'pendingwrites=(\d+)',row['output']))
 assert sha(data['prefetch/lifetime.bin'])=='6e2ca3327c780906b53024600e01391a9d4dd2cb03db0d006f65d66af3f3be48'
 mask=0
 for x in positive:
  mask|=int(re.search(r'domain_mask=([0-9a-fA-F]+)',x['output'])[1],16)
 assert mask==0xfbb0
 cov={k:sum(int(re.search(k+r'=(\d+)',x['output'])[1]) for x in positive) for k in ['stalledvertices','lightwrites','reciprocal','texture3issues']};assert all(v>0 for v in cov.values())
 return {'PASS':True,'scope':__doc__,'DUT':'default-off TX_FE_CONTEXT atop qualifiedd011; all qualified/mutant/prefetch DUT bytes identical, earlier failed fixtures retained separately','primary':total,'reset_boundaries':3,'supported_opcode_mask':hex(mask),'owned_consumer_coverage':cov,'actual_faults_caught':['texture-alias','vertex-release','light-release','domain'],'prefetch_complete_fixtures':len(prefetch),'prefetch_lifetime':prefetch[-1],'added_native_source_FF':1,'cap_FF':32,'RAM':'No new memory/ports/DSP; qualifiedd011operand4banks retained','gross_ALM_cap':250,'native_or_fulltrace_or_actualKH':'Notallocated, nosavingscredit','model_executions_in_packaging':0}
def main():
 assert not O.exists();O.mkdir(parents=True);data={}
 for label,directory in PACKETS.items():
  root=R/'build/gxburst-dma'/directory
  for p in root.rglob('*'):
   if not p.is_file():continue
   rel=p.relative_to(root)
   # Generated build intermediates remain local, retain every ELF and proof input/output.
   if any(q in ['normal','texture-alias','vertex-release','light-release','domain'] for q in rel.parts[:-1]) and p.name!='Vtb_fe_context':continue
   data[label+'/'+str(rel)]=p.read_bytes()
 for name in ['prepare_fe_context_oracle.py','run_fe_context_pair.py','package_fe_context_pair.py','verify_fe_context_pair.py','tb_fe_context.sv','fe_context_pair.cpp']:data['helpers/'+name]=(R/'sim/gpu3d/transaction'/name).read_bytes()
 result=examine(data)
 with (O/'evidence.tar.gz').open('wb') as f:
  with gzip.GzipFile(fileobj=f,mode='wb',mtime=0) as gz:
   with tarfile.open(fileobj=gz,mode='w') as t:
    for n,b in sorted(data.items()):info=tarfile.TarInfo(n);info.size=len(b);info.mode=0o644;t.addfile(info,io.BytesIO(b))
 idx={'archive_sha256':sha((O/'evidence.tar.gz').read_bytes()),'files':{n:{'bytes':len(b),'sha256':sha(b)} for n,b in sorted(data.items())}}
 (O/'evidence-index.json').write_text(json.dumps(idx,indent=2)+'\n');(O/'result.json').write_text(json.dumps(result,indent=2)+'\n')
 # Independent readback: compare indexed paths, sizes and hashes, then re-evaluate frozen verdicts.
 with tarfile.open(O/'evidence.tar.gz') as t:
  read={m.name:t.extractfile(m).read() for m in t.getmembers()};assert set(read)==set(idx['files'])
  for n,b in read.items():assert len(b)==idx['files'][n]['bytes'] and sha(b)==idx['files'][n]['sha256']
 assert examine(read)==result
 (O/'verification.json').write_text(json.dumps({'PASS':True,'archive_files':len(read),'archive_sha256':idx['archive_sha256'],'all_DUT_bytes_equal':True,'model_executions':0},indent=2)+'\n');print(json.dumps(result))
if __name__=='__main__':main()
