"""Read-only whole-list records, clocks, real pair jobs and static fallback eligibility."""
from pathlib import Path
import json,re,struct,hashlib,collections
R=Path(__file__).resolve().parents[3];B=R/'build/gxburst-dma';O=B/'pair-traces-run-01'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def main():
 m=json.loads((O/'manifest.json').read_text());out=[]
 for row in m['runs']:
  n=row['name'];log=(O/(n+'.log')).read_text();result=next(x for x in log.splitlines() if x.startswith('RESULT '));fields=lambda s:{k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',s)};a=fields(result);c=fields(row['control']['result']);assert a['differ']==0 and a['frames']==c['frames'] and a['entries']==c['entries'];assert sha(O/(n+'.records'))==row['control']['sha256']
  profile=[tuple(map(int,x)) for x in re.findall(r'^PROFILE_MATH (\d+) (\d+) (\d+) (\d+)$',log,re.M)];jobs=sum(v for op,st,k,v in profile if op==10 and st==1);done=sum(v for op,st,k,v in profile if op==10 and st==19);assert jobs==done
  data=Path(row['command'][1]).read_bytes();assert sha(Path(row['command'][1]))==row['immutable_input_sha256'];assert data[:8]==b'NDSGX001';at=8;frames=0;mode=0;commands=[]
  while at<len(data) and frames<a['frames']:
   t=data[at];at+=1
   if t==ord('C'):
    cmd=data[at];param=struct.unpack_from('<I',data,at+1)[0];at+=5
    if cmd==0x2a:mode=param>>30
    commands.append((cmd,param,mode))
   elif t==ord('F'):at+=149;frames+=1
   elif t==ord('V'):at+=13+(128+128+128+128+64+16+16+32+16)*1024
   else:raise AssertionError((at,t))
  counts=collections.Counter();adj=0
  for i,(cmd,param,mode) in enumerate(commands):
   if cmd==0x22:
    if mode!=1:counts['TC_other_texture_mode']+=1
    else:
     nxt=commands[i+1][0] if i+1<len(commands) else None
     if nxt in (0x23,0x28):counts['TC1_immediate_VTX16_or_DIFF_static_possible']+=1;adj+=1
     else:counts['TC1_other_following_command_or_end']+=1
  out.append({'name':n,'result':a,'control_result':c,'cycles_delta':a['cycles']-c['cycles'],'percent_clocks_saved':100*(c['cycles']-a['cycles'])/c['cycles'],'writes_waited_delta':a['writesWaited']-c['writesWaited'],'paired_jobs':jobs,'paired_math_clocks':sum(v for op,st,k,v in profile if op==10),'generic_texture_jobs':sum(v for op,st,k,v in profile if op==7 and st==1),'TC_fallback_materialize_cycles':sum(int(v) for v in re.findall(r'^PROFILE_STAGE 77 (\d+)$',log,re.M)),'input_static_eligibility':dict(counts),'eligibility_limit':'Static next-command counts are not decoder dynamic reason counts; e_avail, clip_dirty, light_busy and release timing not separately captured. Realop10 counts authoritative. Other vertex forms/modes retain generic path.','raw_records_sort_exact':True,'readbacks':'Unchanged driver compares every frame16matrix+9vector readbacks, BOX/POS/VEC where present; differ0','log_sha256':sha(O/(n+'.log'))})
 (O/'analysis.json').write_text(json.dumps({'PASS':True,'model_executions':0,'rows':out},indent=2));print(json.dumps(out,indent=2))
if __name__=='__main__':main()
