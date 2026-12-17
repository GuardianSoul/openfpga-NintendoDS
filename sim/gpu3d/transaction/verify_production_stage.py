"""Read-only source reversal, leaf/port contract and two-profile hierarchy verifier."""
from pathlib import Path
import json,hashlib,tarfile,re
R=Path(__file__).resolve().parents[3];O=R/'docs/results/gx-public-driver-review-20261116/production-stage'
def main():
 h=lambda b:hashlib.sha256(b).hexdigest();idx=json.loads((O/'evidence-index.json').read_text());p=O/'evidence.tar.gz';assert h(p.read_bytes())==idx['archive_sha256']
 with tarfile.open(p) as t:d={m.name:t.extractfile(m).read() for m in t.getmembers()}
 assert set(d)==set(idx['files'])
 for n,v in idx['files'].items():assert h(d[n])==v['sha256'] and len(d[n])==v['bytes'],n
 m=json.loads(d['reversal.json']);s=d['source/rtl/gpu3d/gpu3d_geom.sv'].decode();project=s
 for op in reversed(m['operations']):assert project.count(op['after'])==1;project=project.replace(op['after'],op['before'])
 assert project.encode()==d['before.sv']
 for row in m['leaves']:assert h(d['source/'+row['proposed_destination']])==row['sha256']
 def ports(text):
  a=text.index('gx_transaction_eng #(');a=text.index(' u_eng (',a)+len(' u_eng (');z=text.index(');',a);return {p:(v.strip() if v is not None and v.strip() else p) for p,v in re.findall(r'\.(\w+)(?:\(([^()]*)\))?',text[a:z])}
 expected=ports(d['qualified-wrapper.sv'].decode());assert ports(s)==expected;a=s.index('gx_transaction_eng #(');mut=s[:a]+s[a:].replace('.zerodot,',".zerodot(24'b0),",1);assert ports(mut)!=expected
 for enabled in [0,1]:
  data=json.loads(d[f'profile{enabled}.json']);mods={m['addr']:m.get('origName',m.get('name')) for m in data['modulesp']};counts={}
  def walk(x):
   if isinstance(x,dict):
    yield x
    for v in x.values():yield from walk(v)
   elif isinstance(x,list):
    for v in x:yield from walk(v)
  for c in walk(data):
   if c.get('type')=='CELL':name=mods[c['modp']];counts[name]=counts.get(name,0)+1
  assert counts.get('gx_transaction_eng',0)==enabled and counts.get('gpu3d_gxeng',0)==1-enabled
  if enabled:assert counts.get('gpu3d_gxsort',0)==counts.get('gpu3d_gxfront',0)==1
  def params(mod):
   out={}
   for n in mod.get('stmtsp',[]):
    values=n.get('valuep',[])
    if n.get('isParam') and len(values)==1 and values[0].get('type')=='CONST':
     mm=re.fullmatch(r"(\d+)'s?([hbd])([0-9a-fA-F]+)",values[0]['name'])
     if mm:out[n['name']]=int(mm[3],{'h':16,'b':2,'d':10}[mm[2]])
   return out
  top=next(n for n in data['modulesp'] if n.get('origName')=='gpu3d_geom');front=next(n for n in data['modulesp'] if n.get('origName')=='gpu3d_gxfront');assert params(top)['SWAP_NW']==(17 if enabled else 4);assert params(front)['SWAP_VBLANK_SAFE']==enabled

 result=json.loads(d['result.json']);assert result['PASS'] and result['qlint_exit']==0 and len(result['entry_rejections'])==3
 print(json.dumps({'PASS':True,'files':len(d),'leaf_exact':9,'engine_ports':len(expected),'profiles':2,'C++builds':0,'model_executions':0,'runtime_equivalence':'NOT CLAIMED'}))
if __name__=='__main__':main()
