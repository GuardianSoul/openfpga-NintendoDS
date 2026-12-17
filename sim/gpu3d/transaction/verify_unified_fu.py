"""Read-only verification of source, actual ELF, phase/data and fault evidence."""
from pathlib import Path
import json,tarfile,hashlib
R=Path(__file__).resolve().parents[3];D=R/'docs/results/gx-public-driver-review-20261116/unified-fu-prototype';P='build/gxburst-dma/unified-fu-224/'
def h(b):return hashlib.sha256(b).hexdigest()
def main():
 i=json.loads((D/'evidence-index.json').read_text());a=D/'evidence.tar.gz';assert h(a.read_bytes())==i['archive_sha256']
 with tarfile.open(a) as t:
  assert len(t.getnames())==len(set(t.getnames()))==len(i['files']);data={}
  for n,m in i['files'].items():
   b=t.extractfile(n).read();assert len(b)==m['bytes'] and h(b)==m['sha256'],n;data[n]=b
 def j(n):return json.loads(data[P+n])
 for rev in ['v1','v2','v3','v4','v5','engine']:
  for path,digest in j(rev+'-FROZEN.json')['files'].items():
   rel=str(Path(path).relative_to(Path('/home/user/Git/NDS_Pocket-codex-a9-return'))); # frozen original source root; live hashes still use R
   assert h(data[P+rev+'-frozen-source/'+rel])==digest,(rev,rel)
   # Captured build-only references are verified from immutable archive bytes above.
   # Current tracked candidate source must also match this checkout.
   if rev in ['v5','engine'] and not rel.startswith('build/'):assert h((R/rel).read_bytes())==digest,(rev,rel)
  exe='Vtb_unified_engine' if rev=='engine' else 'Vtb_unified_fu';assert h(data[P+'executables/'+rev+'/'+exe])==j(rev+'-binary.json')['sha256']
 assert all(x['accepted'] for x in j('v5-results.json')+j('engine-results.json'))
 assert len(j('v5-results.json'))==6 and len(j('engine-results.json'))==4
 stage=j('stage-result.json');assert stage['PASS'] and stage['gross_new_bits_before_any_removal_credit']==1538
 text=data[P+'v5-fault0.log'].decode();assert 'actualChecks=17809' in text and 'all3=140' in text and 'peak9=7415' in text and 'UFU_EDGE_PASS unsigned_clip_pairs=64' in text
 assert text.count('UFU_LEDGER')==256
 print('UNIFIED_FU_ARCHIVE_PASS files='+str(len(i['files']))+' ELFs=6 actual3client+continuous+ordinaryports+5faults')
if __name__=='__main__':main()
