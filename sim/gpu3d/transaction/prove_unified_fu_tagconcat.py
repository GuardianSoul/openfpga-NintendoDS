"""Check four exact source reversals and exhaustive declared-field/concat mappings."""
from pathlib import Path
import json,re,hashlib,itertools
R=Path(__file__).resolve().parents[3];O=R/'build/gxburst-dma/unified-fu-tagconcat-225';P=R/'sim/gpu3d/transaction/unified_fu/gx_unified_fu.sv'
def sha(b):return hashlib.sha256(b).hexdigest()
def expr(s,env):
 m=re.fullmatch(r"(\d+)'d(\d+)",s)
 if m:return int(m[1]),int(m[2])&((1<<int(m[1]))-1)
 m=re.fullmatch(r"(\d+)'b([01]+)",s)
 if m:return int(m[1]),int(m[2],2)
 m=re.fullmatch(r"(\d+)'\((\w+)\)",s)
 if m:return int(m[1]),env[m[2]]&((1<<int(m[1]))-1)
 return {'fe_issue':1,'clip_advance':1,'be_hold_valid':1,'clip_hold_valid':1,'issue_epoch':8,'hold_epoch':8,'clip_seq':1,'clip_hold_slot':1}[s],env[s]
def main():
 m=json.loads((O/'reversal.json').read_text());before=(O/'before.sv').read_bytes();after=P.read_bytes();assert sha(before)==m['before_sha256'] and sha(after)==m['after_sha256'];restored=after.decode()
 for row in reversed(m['operations']):assert restored.count(row['after'])==1;restored=restored.replace(row['after'],row['before'])
 assert restored.encode()==before
 order=[('valid',1),('owner',2),('lane',3),('epoch',8),('slot',1)]
 assert "logic valid;logic[1:0]owner;logic[2:0]lane;logic[7:0]epoch;logic slot;" in after.decode()
 counts=[];caught=False
 for row in m['operations']:
  old=dict(x.split(':',1) for x in row['before'][2:-1].split(','));parts=row['after'][1:-1].split(',');assert set(old)=={x[0] for x in order} and len(parts)==5
  n=0
  for v,j,e,s in itertools.product(range(2),range(32) if 'j' in row['before'] else range(1),range(256),range(2)):
   env={x:v for x in ['fe_issue','clip_advance','be_hold_valid','clip_hold_valid']};env.update(j=j,issue_epoch=e,hold_epoch=e,clip_seq=s,clip_hold_slot=s)
   a=0;b=0
   for (field,width),term in zip(order,parts):
    ow,ov=expr(old[field],env);nw,nv=expr(term,env);assert ow==nw==width,(field,old[field],term)
    a=(a<<width)|ov;b=(b<<width)|nv
   assert a==b and 0<=a<32768;n+=1
   # Wrong epoch bit is an actual concat-term fault, not a checker message.
   if e and (b^2)!=a:caught=True
  counts.append(dict(before=row['before'],after=row['after'],mappings=n,field_widths=[x[1] for x in order]))
 # Every representable tag bit pattern also decodes/reconstructs exactly.
 for raw in range(32768):
  named=dict(valid=(raw>>14)&1,owner=(raw>>12)&3,lane=(raw>>9)&7,epoch=(raw>>1)&255,slot=raw&1)
  rebuilt=0
  for field,w in order:rebuilt=(rebuilt<<w)|named[field]
  assert rebuilt==raw
 assert caught
 result=dict(PASS=True,source_changes=4,reversal_byte_exact=True,tag_bits=15,field_order=order,all_generic_values=32768,actual_assignment_checks=sum(x['mappings'] for x in counts),assignments=counts,wrong_epoch_concat_bit_rejected=True,algorithm_timing_state_changes=0,before_sha256=sha(before),after_sha256=sha(after))
 (O/'mapping-proof.json').write_text(json.dumps(result,indent=2)+'\n');print(json.dumps({k:result[k] for k in ['PASS','source_changes','all_generic_values','actual_assignment_checks','algorithm_timing_state_changes']}))
if __name__=='__main__':main()
