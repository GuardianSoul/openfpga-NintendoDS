#!/usr/bin/env python3
"""ONE bounded complete renderer gate, same63 scenes. Stop first counterexample."""
from pathlib import Path
import fcntl,hashlib,json,os,resource,shutil,socket,subprocess,time
W=Path(__file__).resolve().parents[3];B=W/'build/raster-context-service-34';G=B/'gate';C=B/'candidate'
STATUS=Path('/home/user/Git/NDS_Pocket/build/coordinator/units/Raster.json')
DISK_CAP=128<<20;RAM_CAP=512<<20;sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
def put(p,x):p.write_text(json.dumps(x,indent=2)+'\n')
def status(phase,workers=[]):
 x=json.loads(STATUS.read_text());x.update(phase=phase,workers=workers,updated_at=time.time(),disk_growth_bound_bytes=DISK_CAP if workers else 0)
 s=json.dumps(x,separators=(',',':'))+'\n';assert len(s.encode())<=2048,len(s.encode());t=STATUS.with_suffix('.ctx-'+str(os.getpid()));t.write_text(s);t.replace(STATUS)
def footprint(p):return sum(x.stat().st_size for x in p.rglob('*')if x.is_file())
def run(cmd,name,scratch,build=False,timeout=600):
 pth=G/(name+'.log');assert not pth.exists();start=time.time();peak=0;stop=None
 with pth.open('x')as log:
  p=subprocess.Popen(cmd,cwd=W,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
  worker=dict(host='Desktop',PID=p.pid,parent_PID=os.getpid(),NI=10,j=4 if build else 1,threads=1,decision='ONE contextstore original/OFF/ON gate',RAMscratch=str(scratch))
  status('CONTEXT_BUILD'if build else'CONTEXT_'+name.upper(),[worker]);put(G/(name+'-process.json'),dict(**worker,command=cmd,at=start))
  while p.poll()is None:
   peak=max(peak,footprint(scratch))
   if peak>RAM_CAP or pth.stat().st_size>16<<20 or time.time()-start>timeout:
    stop='owned RAMscratch/output/time cap';os.killpg(p.pid,15);p.wait(timeout=10);break
   time.sleep(.2)
 r=dict(exit=p.returncode,seconds=time.time()-start,peak_RAMscratch_bytes=peak,stop_reason=stop,log_sha256=sha(pth));put(G/(name+'-result.json'),r);status('CONTEXT_WORKER_REAPED');return r,pth.read_text()
def main():
 os.setpriority(os.PRIO_PROCESS,0,10);resource.setrlimit(resource.RLIMIT_CORE,(0,0))
 assert not(B/'execution-plan-FROZEN.json').exists(),'ONE gate; no silent replay'
 cmd=json.loads((G/'lint-command.json').read_text());sv=[x for x in cmd if x.endswith('.sv')]
 qcmd=['python3','/home/user/Git/NDS_Pocket/tools/ds/qlint.py',str(C/'gpu3d_context_service.sv'),str(C/'gpu3d_front.sv'),str(C/'gpu3d_raster.sv')]
 q=subprocess.run(qcmd,capture_output=True,text=True);(G/'qlint.log').write_text(q.stdout+q.stderr);put(G/'qlint-result.json',dict(command=qcmd,exit=q.returncode,log_sha256=sha(G/'qlint.log')));assert q.returncode==0
 inputs=[p for root in [C,G]for p in root.iterdir()if p.suffix in ['.sv','.cpp','.h']]+[B/'source-seal.json',B/'adaptation.json',B/'gate-adaptation.json',Path(__file__)]
 frozen=dict(source='3720f29e5b13fffa46500a6516e8470ce5c117b3',files={str(p.relative_to(W)):sha(p)for p in inputs},source_seal=sha(B/'source-seal.json'),new_clocks=0)
 put(B/'source-FROZEN.json',frozen)
 put(B/'execution-plan-FROZEN.json',dict(decision='ONE Rootallocated2contextRAM wholefrontprototype; actual63scene old/OFF/ON control/cadence/span/linewrite/pixel gate, then oldwarm reset andactualaddr/owner/writefaults onlyifpositivepasses. STOPfirstnewcounterexample.',source_FROZEN=sha(B/'source-FROZEN.json'),cases=['positive','warm-reset','wrong-address','wrong-owner','dropped-write'],new_fullKH=0,new_native=0,program_changed=False))
 lock=(Path('/home/user/.cache/nds-sim-build.lock')).open('a');status('CONTEXT_BUILD_MUTEX_WAIT');fcntl.flock(lock,fcntl.LOCK_EX)
 mem=int(next(l.split()[1]for l in Path('/proc/meminfo').read_text().splitlines()if l.startswith('MemAvailable:')))*1024
 free=shutil.disk_usage(W).free;shfree=shutil.disk_usage('/dev/shm').free
 assert mem>=12<<30 and mem-RAM_CAP>=12<<30 and free-DISK_CAP>1<<30 and shfree>RAM_CAP,(mem,free,shfree)
 scratch=Path('/dev/shm')/('nds-raster-context-34-'+str(os.getpid()));scratch.mkdir()
 put(G/'admission-after-lock.json',dict(mem_available=mem,disk_free=free,ram_scratch_free=shfree,RAMscratch=str(scratch),RAMscratch_cap=RAM_CAP,disk_cap=DISK_CAP,disk_floor=1<<30,policy='Root latest explicit Desktop1GiBfloor+boundedgrowth overrides oldcoordinator10GiB convention; same sharedmutex/RAM12GiB/j4NI10/t1',at=time.time()))
 profile=json.loads((G/'profile.json').read_text());v=cmd[0]
 build=[v,'--cc','--exe','--build','--assert','-Wno-fatal','-O1','-j','4','--threads','1','--compiler','clang','-MAKEFLAGS','CXX=clang++ VM_PARALLEL_BUILDS=1','--top-module','context_caller','--Mdir',str(scratch),'-CFLAGS','-std=c++20 -O0 -I'+str(G),*['-G'+k+'='+str(x)for k,x in profile.items()],*sv,*[str(G/n)for n in ['driver.cpp','derive.cpp','scenes.cpp']]]
 put(G/'build-command-FROZEN.json',build)
 try:
  br,log=run(build,'build',scratch,True);assert br['exit']==0 and br['stop_reason']is None,log[-6000:]
  exe=G/'Vcontext_caller';shutil.copy2(scratch/'Vcontext_caller',exe);assert footprint(B)<DISK_CAP
  put(G/'ELF-before-runtime.json',dict(sha256=sha(exe),bytes=exe.stat().st_size,source_FROZEN=sha(B/'source-FROZEN.json'),command_FROZEN=sha(G/'build-command-FROZEN.json')))
  # Preserve exact hashes, remove only completed own RAM compiler scratch.
  cleanup={str(p.relative_to(scratch)):dict(bytes=p.stat().st_size,sha256=sha(p))for p in scratch.rglob('*')if p.is_file()};shutil.rmtree(scratch);put(G/'finished-scratch-cleanup.json',dict(files=cleanup,ELF=sha(exe),foreign_touched=False))
  lock.close();scratch.mkdir()
  rows=[]
  for name,args,needle in [('positive',[],None),('warm-reset',['+warm_reset'],None),('wrong-address',['+ctx_wrong_address'],'CONTEXT_'),('wrong-owner',['+ctx_wrong_owner'],'CONTEXT_'),('dropped-write',['+ctx_drop_write'],'CONTEXT_')]:
   runtime=[str(exe),*args];put(G/(name+'-command-FROZEN.json'),dict(command=runtime,ELF=sha(exe),source_FROZEN=sha(B/'source-FROZEN.json')))
   r,log=run(runtime,name,scratch,timeout=600)
   good=(r['exit']!=0 and (needle in log or 'CTX_'in log))if needle else(r['exit']==0 and'PASS_COMPLETE_RENDERER'in log and'%Fatal'not in log)
   rows.append(dict(case=name,PASS=good,**r));put(G/'result.json',dict(PASS=all(x['PASS']for x in rows),rows=rows,source_FROZEN=sha(B/'source-FROZEN.json')))
   print(json.dumps(dict(case=name,PASS=good,tail=log[-1800:])),flush=True)
   if not good:break
  status('CONTEXT_GATE_COMPLETE'if len(rows)==5 and all(x['PASS']for x in rows)else'CONTEXT_FIRST_COUNTEREXAMPLE_STOP')
 finally:
  if not lock.closed:lock.close()
  if scratch.exists()and not any(scratch.iterdir()):scratch.rmdir()
  elif scratch.exists():put(G/'unfinished-own-scratch.json',dict(path=str(scratch),bytes=footprint(scratch),no_auto_cleanup=True))
  status('CONTEXT_GATE_TERMINAL_'+('PASS'if(G/'result.json').exists()and json.loads((G/'result.json').read_text())['PASS']and len(json.loads((G/'result.json').read_text())['rows'])==5 else'STOPPED'))
if __name__=='__main__':main()
