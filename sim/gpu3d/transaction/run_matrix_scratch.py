"""Bounded matrix scratch gate, serial Desktop mutex builds, no replay/native."""
from pathlib import Path
import subprocess,json,os,fcntl,re,time,sys,hashlib,shutil
R=Path(__file__).resolve().parents[3];O=R/'build/gxburst-dma/matrix-scratch-220';S=Path('/home/user/Git/NDS_Pocket/build/coordinator/units/CPUCompression.json')
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def status(phase,child=None):
 d=json.loads(S.read_text());d.update(phase=phase,workers=[dict(host='Desktop',PID=os.getpid(),child=child,NI=os.getpriority(os.PRIO_PROCESS,0),threads=1,jobs=4)],updated_at=time.time());q=S.with_suffix('.tmp');q.write_text(json.dumps(d,separators=(',',':')));q.replace(S)
def run(cmd,name):
 (O/(name+'.command.json')).write_text(json.dumps(cmd,indent=2)+'\n')
 with (O/(name+'.log')).open('w') as f:
  p=subprocess.Popen(cmd,cwd=O,stdout=f,stderr=subprocess.STDOUT);status('220-'+name,p.pid);rc=p.wait()
 (O/(name+'.exit.json')).write_text(json.dumps(dict(exit=rc))+'\n');print(name,rc,flush=True);return rc,(O/(name+'.log')).read_text()
def main():
 os.setpriority(os.PRIO_PROCESS,0,10);stage=sys.argv[1];frozen=O/('before-storage-FROZEN.json' if stage=='exclusion' else 'prototype-FROZEN.json')
 for rel,h in json.loads(frozen.read_text())['files'].items():assert sha(O/rel)==h,rel
 src=[str(O/'candidate'/p) for p in json.loads((O/'sources.json').read_text())]+[str(O/(n+'.sv')) for n in ['gx_math_before','gx_eng_before','gx_geom_before','tb_matrix_scratch']]
 v='build/tools/oss-cad-suite/bin/verilator'
 base=[v,'--cc','--exe','--build','-j','4','--threads','1','--assert','--public-flat-rw','-Wno-fatal','--top-module','tb_matrix_scratch',*src,str(O/'matrix_pair.cpp'),'--Mdir',str(O/(stage+'-obj'))]
 lint=[x for x in base if x not in ['--cc','--exe','--build',str(O/'matrix_pair.cpp')]];i=lint.index('-j');del lint[i:i+2];lint+=['--lint-only']
 rc,log=run(lint,stage+'-lint');assert rc==0,log[-5000:]
 rc,log=run(['python3','/home/user/Git/NDS_Pocket/tools/ds/qlint.py',*src[:-4]],stage+'-qlint');assert rc==0,log[-5000:]
 with open('/home/user/.cache/nds-sim-build.lock','w') as lock:
  status('220-'+stage+'-mutex-wait');fcntl.flock(lock,fcntl.LOCK_EX)
  mem=int(re.search(r'MemAvailable:\s+(\d+)',Path('/proc/meminfo').read_text())[1]);assert mem>=12<<20
  (O/(stage+'-resource.json')).write_text(json.dumps(dict(MemAvailable_kB=mem,disk_free=shutil.disk_usage(O).free,NI=os.getpriority(os.PRIO_PROCESS,0),threads=1,jobs=4),indent=2)+'\n')
  rc,log=run(base,stage+'-build');assert rc==0,log[-5000:]
 exe=O/(stage+'-obj/Vtb_matrix_scratch');(O/(stage+'-binary.json')).write_text(json.dumps(dict(sha256=sha(exe),size=exe.stat().st_size))+'\n')
 cases=[('normal',['matrix-sensitive.bin','reset'],True),('mode3',['mode3.bin'],True),('fences',['fences.bin'],True),('finite-mixed',['finite-mixed.bin'],True),('overlap',['matrix-sensitive.bin','1'],False)]
 if stage!='exclusion':cases +=[(name,['matrix-sensitive.bin',str(i)],False)for i,name in [(2,'row-permutation'),(3,'stale-return'),(4,'early-live'),(5,'mode2-destination')]]
 results=[]
 for name,args,positive in cases:
  rc,log=run([str(exe),str(O/args[0]),*args[1:]],stage+'-'+name)
  ok=(rc==0 and 'PAIR_PASS' in log) if positive else (rc!=0 and ('SCRATCH' in log or 'PAIR' in log))
  results.append(dict(case=name,exit=rc,expected=positive,accepted=ok,tail=log[-1500:]));(O/(stage+'-results.json')).write_text(json.dumps(results,indent=2)+'\n');assert ok,log[-5000:]
 status('220-'+stage+'-terminal');print('ALL_EXPECTED',flush=True)
if __name__=='__main__':main()
