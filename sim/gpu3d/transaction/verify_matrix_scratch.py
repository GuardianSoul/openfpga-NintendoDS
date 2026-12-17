"""Verify retained matrix-scratch proof archive without building or executing models."""
from pathlib import Path
import json,hashlib,tarfile
R=Path(__file__).resolve().parents[3];D=R/'docs/results/gx-public-driver-review-20261116/matrix-scratch-prototype';PREFIX='build/gxburst-dma/matrix-scratch-220/'
def digest(b):return hashlib.sha256(b).hexdigest()
def main():
 index=json.loads((D/'evidence-index.json').read_text());a=D/'evidence.tar.gz';assert digest(a.read_bytes())==index['archive_sha256']
 with tarfile.open(a) as t:
  names=t.getnames();assert len(names)==len(set(names))==len(index['files']);data={}
  for n,meta in index['files'].items():
   b=t.extractfile(n).read();assert digest(b)==meta['sha256'] and len(b)==meta['bytes'],n;data[n]=b
 def j(n):return json.loads(data[PREFIX+n])
 for rel,h in j('before-storage-FROZEN.json')['files'].items():assert digest(data[PREFIX+'exclusion-frozen/'+rel])==h,rel
 for rel,h in j('prototype-FROZEN.json')['files'].items():assert digest(data[PREFIX+rel])==h,rel
 for rel,h in j('prototype-FROZEN.json')['production_files'].items():assert digest(data[rel])==h and digest((R/rel).read_bytes())==h,rel
 for stage,count in [('exclusion',5),('prototype-v2',9)]:
  rows=j(stage+'-results.json');assert len(rows)==count and all(x['accepted'] for x in rows)
 for case in ['normal','mode3','fences','finite-mixed']:assert data[PREFIX+'exclusion-'+case+'.log']==data[PREFIX+'prototype-v2-'+case+'.log']
 assert j('synthesis-view-result.json')['PASS']
 for n in ['exclusion-obj','prototype-v2-obj']:assert digest(data[PREFIX+n+'/Vtb_matrix_scratch'])==j(('exclusion' if n.startswith('exclusion') else 'prototype-v2')+'-binary.json')['sha256']
 print('MATRIX_SCRATCH_ARCHIVE_PASS files='+str(len(names)))
if __name__=='__main__':main()
