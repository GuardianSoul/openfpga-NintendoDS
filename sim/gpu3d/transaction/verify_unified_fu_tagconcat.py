"""Verify exact concat-only source change and original/new retained proof archives."""
from pathlib import Path
import json,tarfile,hashlib
R=Path(__file__).resolve().parents[3];D=R/'docs/results/gx-public-driver-review-20261116/unified-fu-tagconcat';P='build/gxburst-dma/unified-fu-tagconcat-225/'
def h(b):return hashlib.sha256(b).hexdigest()
def archive(d):
 i=json.loads((d/'evidence-index.json').read_text());a=d/'evidence.tar.gz';assert h(a.read_bytes())==i['archive_sha256'];data={}
 with tarfile.open(a) as t:
  assert len(t.getnames())==len(set(t.getnames()))==len(i['files'])
  for n,m in i['files'].items():
   b=t.extractfile(n).read();assert h(b)==m['sha256'] and len(b)==m['bytes'];data[n]=b
 return i,data
def main():
 i,d=archive(D);old_i,_=archive(R/'docs/results/gx-public-driver-review-20261116/unified-fu-prototype');result=json.loads((D/'result.json').read_text());assert old_i['archive_sha256']==result['original_proof_archive_sha256']
 m=json.loads(d[P+'mapping-proof.json']);s=(R/'sim/gpu3d/transaction/unified_fu/gx_unified_fu.sv').read_bytes();assert h(s)==m['after_sha256'];restored=s.decode()
 for op in reversed(json.loads(d[P+'reversal.json'])['operations']):assert restored.count(op['after'])==1;restored=restored.replace(op['after'],op['before'])
 assert restored.encode()==d[P+'before.sv'] and h(restored.encode())==m['before_sha256']
 assert m['source_changes']==4 and m['all_generic_values']==32768 and m['actual_assignment_checks']==67584
 for rev in ['compat','engine']:
  f=json.loads(d[P+rev+'-FROZEN.json'])
  for path,digest in f['files'].items():
   rel=str(Path(path).relative_to(Path('/home/user/Git/NDS_Pocket-codex-a9-return')));assert h(d[P+rev+'-frozen-source/'+rel])==digest
   # Build-only test references remain immutable archive-verified; source matches checkout.
   if not rel.startswith('build/'):assert h((R/rel).read_bytes())==digest
  b=json.loads(d[P+rev+'-binary.json']);exe='Vtb_unified_fu' if rev=='compat' else 'Vtb_unified_engine';assert h(d[P+'executables/'+rev+'/'+exe])==b['sha256']
 assert result['PASS'] and result['all_ten_positive_negative_logs_byte_identical'] and not result['native_fullreplay_chipfit_executed']
 print('UFU_TAGCONCAT_ARCHIVE_PASS files='+str(len(i['files']))+' original265fileproofpreserved/2newELFs/4sourcepatterns')
if __name__=='__main__':main()
