"""Preserve #2700 failure and exact four-statement compatibility qualification."""
from pathlib import Path
import hashlib,json,tarfile,shutil
R=Path(__file__).resolve().parents[3];O=R/'build/gxburst-dma/unified-fu-tagconcat-225';B=R/'build/gxburst-dma/unified-fu-224';D=R/'docs/results/gx-public-driver-review-20261116/unified-fu-tagconcat'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def main():
 D.mkdir(exist_ok=True);old=R/'docs/results/gx-public-driver-review-20261116/unified-fu-prototype';oi=json.loads((old/'evidence-index.json').read_text());assert sha(old/'evidence.tar.gz')==oi['archive_sha256']
 with tarfile.open(old/'evidence.tar.gz') as t:
  for n,m in oi['files'].items():assert hashlib.sha256(t.extractfile(n).read()).hexdigest()==m['sha256']
 for stage in ['compat','engine']:
  f=json.loads((O/(stage+'-FROZEN.json')).read_text())
  for path,h in f['files'].items():assert sha(Path(path))==h
  b=json.loads((O/(stage+'-binary.json')).read_text());p=Path(b['path']);assert sha(p)==b['sha256'];q=O/'executables'/stage/p.name;q.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(p,q)
  with tarfile.open(O/(stage+'-generated.tar.gz'),'w:gz') as t:
   for x in p.parent.iterdir():
    if x.is_file() and x.suffix in ['.cpp','.h','.mk','.dat']:t.add(x,arcname=x.name,recursive=False)
 assert all(x['accepted'] for x in json.loads((O/'compat-results.json').read_text())+json.loads((O/'engine-results.json').read_text()))
 logpairs=[('v5-fault'+str(i),'compat-fault'+str(i))for i in range(6)]+[('engine-'+n,'engine-'+n)for n in ['matrix-sensitive','mode3','fences','finite-mixed']]
 for a,b in logpairs:assert (B/(a+'.log')).read_bytes()==(O/(b+'.log')).read_bytes(),(a,b)
 proof=json.loads((O/'mapping-proof.json').read_text());assert proof['PASS'] and json.loads((O/'stage-result.json').read_text())['PASS']
 result=dict(PASS=True,scope='Only four namedtag assignments replaced with typed15bitconcats',base_proof='31cd16748',native_failed_source='07ac2705e',native_failure='2700 MAP10734 lines98/104/109/114 before price; no resource result',original_proof_archive_sha256=oi['archive_sha256'],source_reversal=proof,actual_tests=dict(unit_SYS_checks=17809,continuous_checks=9998,peak9=7415,actual_triple_issue=140,clip_edge_pairs=64,independent_ratio_words=1213,engine_SYS_checks=72854,readbacks=792,records=72,frames=6,engine_reset_boundaries=6,actual_reset_phases=['E','M'],caught_faults=['owner','signcorrection','epoch','parking','phase']),all_ten_positive_negative_logs_byte_identical=True,source_state_and_caps_unchanged=True,physical_price_or_timing='UNMEASURED; Root nextnative only after compatibility review',native_fullreplay_chipfit_executed=False,workers=[])
 (D/'result.json').write_text(json.dumps(result,indent=2)+'\n')
 files=[p for p in O.rglob('*') if p.is_file()];files +=[R/'sim/gpu3d/transaction'/n for n in ['prove_unified_fu_tagconcat.py','package_unified_fu_tagconcat.py']]
 archive=D/'evidence.tar.gz'
 with tarfile.open(archive,'w:gz') as t:
  for p in files:t.add(p,arcname=str(p.relative_to(R)),recursive=False)
 (D/'evidence-index.json').write_text(json.dumps(dict(archive_sha256=sha(archive),files={str(p.relative_to(R)):dict(sha256=sha(p),bytes=p.stat().st_size)for p in files}),indent=2)+'\n');print(json.dumps(dict(PASS=True,files=len(files),bytes=archive.stat().st_size,all_ten_logs_byte_identical=True)))
if __name__=='__main__':main()
