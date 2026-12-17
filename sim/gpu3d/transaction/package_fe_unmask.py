"""Archive original58c prior consumer invariant, then narrow unmask and mask-independent proofs."""
from pathlib import Path
import json,hashlib,re,tarfile,gzip,io
R=Path(__file__).resolve().parents[3];O=R/'docs/results/gx-public-driver-review-20261116/fe-unmask-bounded';ORACLE=Path('/home/user/Git/NDS_Pocket-codex-a9-return/build/gxburst-dma/pair-speed-pin-01')
PACKETS={'pre':'fe-lease-pre-complete-01','pre-vertex':'fe-lease-pre-vertex-01','pre-light':'fe-lease-pre-light-01','pre-803':'fe-lease-pre-803-02','post':'fe-unmask-post-01','borrow':'fe-unmask-borrow-01','light':'fe-unmask-light-01','alias':'fe-unmask-alias-01','domain':'fe-unmask-domain-01','post-803':'fe-unmask-803-01'}
def sha(b):return hashlib.sha256(b).hexdigest()
def examine(data):
 oracle=json.loads(data['oracle/FROZEN.json'])['files']
 for n,h in oracle.items():assert sha(data['oracle/'+n])==h,n
 for label in PACKETS:
  f=json.loads(data[label+'/FROZEN.json'])['files'];assert all(sha(data[label+'/'+n])==h for n,h in f.items())
  m=json.loads(data[label+'/manifest.json']);assert m['oracle']==sha(data['oracle/FROZEN.json'])
  for n in oracle:
   if n.startswith('control/'):
    rel=n[len('control/'):];expected=data['oracle/'+n] if label.startswith('pre') else data['post/candidate/'+rel];assert data[label+'/candidate/'+rel]==expected,(label,rel)
  for name in ['gx_math','gx_transaction_eng','gpu3d_geom_transaction']:
   s=data[label+'/'+name+'_58c.sv'].decode().replace('module gpu3d_geom_58c #(','module gpu3d_geom_transaction #(').replace('gx_transaction_eng_58c #(','gx_transaction_eng #(').replace('gx_math_58c #(','gx_math #(');assert s.encode()==data['oracle/control/sim/gpu3d/transaction/'+name+'.sv']
  for v in m['variants']:
   assert sha(data[label+'/'+v['name']+'/Vtb_fe_lease'])==json.loads(data[label+'/'+v['name']+'.binary.json'])['sha256']
   assert json.loads(data[label+'/'+v['name']+'-build.exit.json'])['exit']==0
  assert json.loads(data[label+'/qlint.exit.json'])['exit']==0
  rows=json.loads(data[label+'/results.json'])
  for row in rows:
   assert data[label+'/'+row['name']+'-'+row['fixture']+'.log'].decode()==row['output']
   if label in ['pre','pre-803','post','post-803']:assert row['exit']==0 and 'PAIR_PASS' in row['output']
   else:assert row['exit']!=0
   if label in ['pre-vertex','pre-light']:assert 'FE_LEASE observable consumer unowned' in row['output']
   if label=='borrow':assert 'FE_LEASE borrowed raw clobbered' in row['output']
   if label=='light':assert 'owned LVWRITE differs' in row['output']
   if label=='alias':assert 'original texture operand differs' in row['output']
   if label=='domain':assert 'unsupported routed domain' in row['output']
 prior=json.loads(data['prior-invariant-before-unmask.json']);assert prior['PASS'] and prior['before_width_RTL_edit']
 for label in ['pre','pre-803']:
  a=json.loads(data[label+'/results.json']);b=json.loads(data[('post' if label=='pre' else 'post-803')+'/results.json']);assert len(a)==len(b)
  for x,y in zip(a,b):assert x['fixture']==y['fixture'] and x['output']==y['output']
 s0=data['oracle/control/sim/gpu3d/transaction/gx_math.sv'].decode();s1=data['post/candidate/sim/gpu3d/transaction/gx_math.sv'].decode();old="assign result_raw=FE_CONTEXT?(fe_owner_live?{raw0[287:256],result_work[255:224],raw0[223:128],result_work[127:0]}:288'b0):result_work;";new="assign result_raw=FE_CONTEXT?{raw0[287:256],result_work[255:224],raw0[223:128],result_work[127:0]}:result_work;";assert s0.replace(old,new)==s1
 return {'PASS':True,'scope':__doc__,'prior_observable_invariant_and_actual_faults_before_edit':True,'primary_fixtures':6,'prefetch_fixtures':7,'all_prior_post_fields_cycles_coverage_exact':True,'post_functional_faults':['borrowed raw clobber','premature LV consumer skip','transformed texture alias','unsupported routed opcode'],'obsolete_earlyrelease_post_credit':False,'functional_gx_math_diff':'Only remove dead-owner zero mux; no legitimate field dropped/forced','native':'Not allocated; memorypruning/packing unknown, no savingscredit','full58c_traces':'HOLD','speed_prototype':'Independent originalworktree; no pairedspeed build/proof here'}
def main():
 assert not O.exists();data={}
 for label,root in [('oracle',ORACLE),*[(k,R/'build/gxburst-dma'/v) for k,v in PACKETS.items()]]:
  for p in root.rglob('*'):
   if not p.is_file():continue
   rel=p.relative_to(root)
   if any(q in ['normal','vertex-release','light-release','borrow-clobber','light-consumer','texture-alias','domain'] for q in rel.parts[:-1]) and p.name!='Vtb_fe_lease':continue
   data[label+'/'+str(rel)]=p.read_bytes()
 for n in ['prior-invariant-before-unmask.json','sparse-doc-cleanup.json','lease-resource-cleanup.json']:data[n]=(R/'build/gxburst-dma'/n).read_bytes()
 for n in ['tb_fe_lease.sv','fe_lease_pair.cpp','run_fe_lease_pair.py','package_fe_unmask.py','verify_fe_unmask.py']:data['helpers/'+n]=(R/'sim/gpu3d/transaction'/n).read_bytes()
 result=examine(data);O.mkdir(parents=True)
 with (O/'evidence.tar.gz').open('wb') as f:
  with gzip.GzipFile(fileobj=f,mode='wb',mtime=0) as gz:
   with tarfile.open(fileobj=gz,mode='w') as t:
    for n,b in sorted(data.items()):m=tarfile.TarInfo(n);m.size=len(b);m.mode=0o644;t.addfile(m,io.BytesIO(b))
 index={'archive_sha256':sha((O/'evidence.tar.gz').read_bytes()),'files':{n:{'bytes':len(b),'sha256':sha(b)} for n,b in sorted(data.items())}};(O/'evidence-index.json').write_text(json.dumps(index,indent=2)+'\n');(O/'result.json').write_text(json.dumps(result,indent=2)+'\n');print(json.dumps({'files':len(data),'bytes':(O/'evidence.tar.gz').stat().st_size,'PASS':True}))
if __name__=='__main__':main()
