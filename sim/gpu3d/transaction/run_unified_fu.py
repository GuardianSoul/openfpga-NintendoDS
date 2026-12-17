"""Allocated ONE complete FU gate. Serial build, NI10/j4/t1; no native/replay."""
from pathlib import Path
import json,hashlib,subprocess,fcntl,os,re,time,shutil,sys
R=Path(__file__).resolve().parents[3];D=R/'sim/gpu3d/transaction/unified_fu';O=R/'build/gxburst-dma/unified-fu-224';S=Path('/home/user/Git/NDS_Pocket/build/coordinator/units/CPUCompression.json');V='build/tools/oss-cad-suite/bin/verilator'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def status(phase,pid=None):
 d=json.loads(S.read_text());d.update(phase='224-'+phase,workers=[dict(host='Desktop',PID=os.getpid(),child=pid,NI=10,jobs=4,threads=1)],updated_at=time.time());q=S.with_suffix('.tmp');q.write_text(json.dumps(d,separators=(',',':')));q.replace(S)
def run(cmd,name):
 (O/(name+'.command.json')).write_text(json.dumps(cmd,indent=2)+'\n')
 with (O/(name+'.log')).open('w') as f:
  p=subprocess.Popen(cmd,cwd=R,stdout=f,stderr=subprocess.STDOUT,start_new_session=True);status(name,p.pid);rc=p.wait()
 (O/(name+'.exit.json')).write_text(json.dumps(dict(exit=rc))+'\n');print(name,rc,flush=True);return rc,(O/(name+'.log')).read_text()
def main():
 os.setpriority(os.PRIO_PROCESS,0,10);rev=sys.argv[1];files=[O/'control/rtl/gpu3d'/n for n in ['gpu3d_ram.sv','gpu3d_gxdiv.sv']]+[D/n for n in ['gx_math.sv','gx_ratio.sv','gx_unified_fu.sv','tb_unified_fu.sv']]+[O/'gx_math_ref.sv',O/'gx_ratio_ref.sv'];cpp=D/'check.cpp';obj=Path('/dev/shm')/('cpucompression224-'+rev) if os.environ.get('UFU_RAM_SCRATCH') else O/(rev+'-obj')
 base=[V,'--cc','--exe','--build','-j','4','--threads','1','--assert','--public-flat-rw','-Wno-fatal','-DGX_FU_FAULT_TEST','--top-module','tb_unified_fu',*[str(p) for p in files],str(cpp),'--Mdir',str(obj),'-CFLAGS','-std=c++20 -O1']
 lint=[x for x in base if x not in ['--cc','--exe','--build',str(cpp)]];i=lint.index('-j');del lint[i:i+2];lint.append('--lint-only');rc,log=run(lint,rev+'-lint');assert rc==0,log[-4000:]
 if os.environ.get('UFU_LINT_ONLY'):return
 frozen={str(p):sha(p) for p in list(D.glob('*.sv'))+list(D.glob('*.cpp'))+[O/'gx_math_ref.sv',O/'gx_ratio_ref.sv']};(O/(rev+'-FROZEN.json')).write_text(json.dumps(dict(scope=__doc__,files=frozen),indent=2)+'\n')
 for path,h in frozen.items():
  p=Path(path);q=O/(rev+'-frozen-source')/p.relative_to(R);q.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(p,q)
 with open('/home/user/.cache/nds-sim-build.lock','w') as lock:
  status('mutex-wait');fcntl.flock(lock,fcntl.LOCK_EX);mem=int(re.search(r'MemAvailable:\s+(\d+)',Path('/proc/meminfo').read_text())[1]);assert mem>=12<<20
  assert os.environ.get('UFU_RAM_SCRATCH') or shutil.disk_usage(O).free>=1024**3+384*1024**2,'Use cappedRAMscratch rather than breach disk floor'
  if os.environ.get('UFU_RAM_SCRATCH'):assert not obj.exists() and shutil.disk_usage('/dev/shm').free>=512*1024**2
  (O/(rev+'-resource.json')).write_text(json.dumps(dict(MemAvailable_kB=mem,disk_free=shutil.disk_usage(O).free,NI=10,jobs=4,threads=1),indent=2)+'\n');rc,log=run(base,rev+'-build');assert rc==0,log[-5000:]
 assert not os.environ.get('UFU_RAM_SCRATCH') or sum(p.stat().st_size for p in obj.rglob('*') if p.is_file())<=512*1024**2
 exe=obj/'Vtb_unified_fu';(O/(rev+'-binary.json')).write_text(json.dumps(dict(path=str(exe),sha256=sha(exe),size=exe.stat().st_size))+'\n')
 results=[]
 for fault in range(6):
  rc,log=run([str(exe),str(fault)],rev+'-fault'+str(fault));ok=(rc==0 and 'UFU_PASS' in log) if fault==0 else (rc!=0 and ('UFU' in log or 'FAIL' in log));results.append(dict(fault=fault,exit=rc,accepted=ok,tail=log[-2500:]));(O/(rev+'-results.json')).write_text(json.dumps(results,indent=2)+'\n');assert ok,log[-5000:]
 for p,h in frozen.items():assert sha(Path(p))==h,p
 status('bounded-terminal');print('ALL_EXPECTED',flush=True)
if __name__=='__main__':main()
