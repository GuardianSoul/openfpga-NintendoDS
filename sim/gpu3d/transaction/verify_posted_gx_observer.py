"""Read-only hash/source-binding/no-drive verification; no compiler or model."""
from pathlib import Path
import json,tarfile,hashlib,re,subprocess
R=Path(__file__).resolve().parents[3];D=R/'docs/results/gx-public-driver-review-20261116/posted-gx-observer';P='build/gxburst-dma/posted-gx-observer-228/'
def h(b):return hashlib.sha256(b).hexdigest()
def main():
 i=json.loads((D/'index.json').read_text());a=D/'overlay.tar.gz';assert h(a.read_bytes())==i['archive_sha256'];data={}
 with tarfile.open(a) as t:
  assert len(t.getnames())==len(set(t.getnames()))==len(i['files'])
  for n,m in i['files'].items():
   b=t.extractfile(n).read();assert h(b)==m['sha256'] and len(b)==m['bytes'];data[n]=b
 f=json.loads(data[P+'FROZEN.json'])
 for rel,w in f['files'].items():assert h(data[P+rel])==w,rel
 m=json.loads((D/'manifest.json').read_text());assert json.loads(data[P+'manifest.json'])==m
 obs=data[P+'overlay/sim/pocket_ds/gx_posted_observer.svh'].decode();tb=data[P+'overlay/sim/pocket_ds/tb_ds_pocket.sv'].decode();base=data[P+'before-tb.sv'].decode()
 assert tb.replace(m['overlay_include'],'',1)==base and tb.count(m['overlay_include'])==1
 assert h(obs.encode())==m['observer_sha256'] and h(tb.encode())==m['overlay_tb_sha256']
 assert obs==(R/'sim/pocket_ds/observers/gx_posted_observer.svh').read_text()
 assert not re.search(r'\bdut(?:\.\w+)+(?:\[[^]]+\])*\s*(?:=(?!=)|<=(?!=)|\+\+|--)',obs)
 assert set(re.findall(r'\$[A-Za-z][\w$]*',obs))=={'$test$plusargs','$display'}
 assert not re.search(r'(^|\s)#\s*\d',obs)
 source={}
 assert len(m['compiled137_before'])==137
 for rel,w in m['compiled137_before'].items():
  b=subprocess.check_output(['git','show',m['source']+':'+rel],cwd=R);assert h(b)==w,rel;source[rel]=b.decode()
 for binding in m['bindings']:
  assert source[binding['source']].splitlines()[binding['line']-1].strip()==binding['declaration']
 assert len(m['bindings'])==36
 print('POSTED_GX_OBSERVER_STATIC_PASS 137inputs/36readbindings/oneinclude/DUTwrites0; compile/runtime NOTRUN')
if __name__=='__main__':main()
