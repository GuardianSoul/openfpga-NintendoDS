"""Bounded ordinary-port d011/UFU engine pair; no full-list/game/native run."""
from pathlib import Path
import json,hashlib,subprocess,os,fcntl,re,shutil,time
R=Path(__file__).resolve().parents[3];O=R/'build/gxburst-dma/unified-fu-224';D=R/'sim/gpu3d/transaction/unified_fu';B=R/'build/gxburst-dma/matrix-scratch-220';S=Path('/home/user/Git/NDS_Pocket/build/coordinator/units/CPUCompression.json');V='build/tools/oss-cad-suite/bin/verilator'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def status(phase,pid=None):
 d=json.loads(S.read_text());d.update(phase='224-'+phase,workers=[dict(host='Desktop',PID=os.getpid(),child=pid,NI=10,jobs=4,threads=1)],updated_at=time.time());q=S.with_suffix('.tmp');q.write_text(json.dumps(d,separators=(',',':')));q.replace(S)
def run(cmd,name):
 (O/(name+'.command.json')).write_text(json.dumps(cmd,indent=2)+'\n')
 with (O/(name+'.log')).open('w') as f:
  p=subprocess.Popen(cmd,cwd=R,stdout=f,stderr=subprocess.STDOUT);status(name,p.pid);rc=p.wait()
 (O/(name+'.exit.json')).write_text(json.dumps(dict(exit=rc))+'\n');print(name,rc,flush=True);return rc,(O/(name+'.log')).read_text()
def main():
 os.setpriority(os.PRIO_PROCESS,0,10);proof=json.loads((O/'v4-results.json').read_text());assert len(proof)==6 and all(x['accepted'] for x in proof)
 src=[]
 for rel in json.loads((B/'sources.json').read_text()):
  p=D/Path(rel).name if (D/Path(rel).name).exists() else O/'control'/rel;src.append(str(p))
 src.append(str(D/'gx_unified_fu.sv'))
 for name,new in [('gx_math','gx_math_engine_ref'),('gx_transaction_eng','gx_eng_engine_ref'),('gpu3d_geom_transaction','gx_geom_engine_ref')]:
  t=(O/'control/sim/gpu3d/transaction'/(name+'.sv')).read_text().replace('module '+name+' #(','module '+new+' #(')
  if name=='gx_transaction_eng':t=t.replace('gx_math #(','gx_math_engine_ref #(')
  if name=='gpu3d_geom_transaction':t=t.replace('gx_transaction_eng #(','gx_eng_engine_ref #(')
  p=O/(new+'.sv');p.write_text(t);src.append(str(p))
 top=(B/'exclusion-frozen/tb_matrix_scratch.sv').read_text().replace('module tb_matrix_scratch #','module tb_unified_engine #').replace('input logic clk,rst,tick,','input logic clk,clk_2x,rst,tick,').replace('gx_geom_before #','gx_geom_engine_ref #').replace(".clk_2x(1'b0)",'.clk_2x')
 key='.TX_OPERAND_PAGES(1),.TX_MUT_OP_INDEX';assert top.count(key)==1;top=top.replace(key,'.TX_UNIFIED_FU(1),'+key)
 p=O/'tb_unified_engine.sv';p.write_text(top);src.append(str(p))
 cpp=(B/'exclusion-frozen/matrix_pair.cpp').read_text().replace('Vtb_matrix_scratch','Vtb_unified_engine').replace('d.clk=0;d.tick=', 'd.clk=0;d.clk_2x=0;d.tick=')
 cpp=cpp.replace('d.clk=1;d.eval();++clocks;', 'd.clk=1;d.clk_2x=1;d.eval();d.clk_2x=0;d.eval();d.clk=0;d.clk_2x=1;d.eval();d.clk_2x=0;d.eval();++clocks;')
 p=O/'unified_engine.cpp';p.write_text(cpp)
 for n in ['matrix-sensitive.bin','mode3.bin','fences.bin','finite-mixed.bin']:assert sha(B/n)==json.loads((B/'before-storage-FROZEN.json').read_text())['files'][n]
 frozen={str(p):sha(p) for p in [*map(Path,src),O/'unified_engine.cpp']};(O/'engine-FROZEN.json').write_text(json.dumps(dict(scope=__doc__,files=frozen),indent=2)+'\n')
 snap=O/'engine-frozen-source'
 for path,h in frozen.items():
  p=Path(path);q=snap/p.relative_to(R);q.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(p,q)
 obj=Path('/dev/shm/cpucompression224-engine');assert not obj.exists();cmd=[V,'--cc','--exe','--build','-j','4','--threads','1','--assert','--public-flat-rw','-Wno-fatal','--top-module','tb_unified_engine',*src,str(O/'unified_engine.cpp'),'--Mdir',str(obj),'-CFLAGS','-std=c++20 -O1']
 lint=[x for x in cmd if x not in ['--cc','--exe','--build',str(O/'unified_engine.cpp')]];i=lint.index('-j');del lint[i:i+2];lint.append('--lint-only');rc,log=run(lint,'engine-lint');assert rc==0,log[-4000:]
 with open('/home/user/.cache/nds-sim-build.lock','w') as lock:
  status('engine-mutex-wait');fcntl.flock(lock,fcntl.LOCK_EX);mem=int(re.search(r'MemAvailable:\s+(\d+)',Path('/proc/meminfo').read_text())[1]);assert mem>=12<<20 and shutil.disk_usage('/dev/shm').free>=512*1024**2
  (O/'engine-resource.json').write_text(json.dumps(dict(MemAvailable_kB=mem,NI=10,jobs=4,threads=1,RAM_scratch_cap=512*1024**2),indent=2)+'\n');rc,log=run(cmd,'engine-build');assert rc==0,log[-5000:]
 assert sum(p.stat().st_size for p in obj.rglob('*') if p.is_file())<=512*1024**2
 exe=obj/'Vtb_unified_engine';(O/'engine-binary.json').write_text(json.dumps(dict(path=str(exe),sha256=sha(exe),size=exe.stat().st_size))+'\n');results=[]
 for name in ['matrix-sensitive','mode3','fences','finite-mixed']:
  rc,log=run([str(exe),str(B/(name+'.bin'))]+(['reset'] if name=='matrix-sensitive' else []),'engine-'+name);ok=rc==0 and 'PAIR_PASS' in log;results.append(dict(name=name,exit=rc,accepted=ok,tail=log[-2000:]));(O/'engine-results.json').write_text(json.dumps(results,indent=2)+'\n');assert ok,log[-5000:]
 for p,h in frozen.items():assert sha(Path(p))==h
 status('engine-bounded-terminal');print('ENGINE_BOUNDED_PASS',flush=True)
if __name__=='__main__':main()
