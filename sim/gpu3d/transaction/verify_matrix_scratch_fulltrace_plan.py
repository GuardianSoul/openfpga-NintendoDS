"""Read-only source/command/control hash verification; never launch a model."""
from pathlib import Path
import json,hashlib,tarfile
R=Path(__file__).resolve().parents[3];D=R/'docs/results/gx-public-driver-review-20261116/matrix-scratch-fulltrace-plan'
def sha(p):
 h=hashlib.sha256()
 with p.open('rb') as f:
  for b in iter(lambda:f.read(1<<20),b''):h.update(b)
 return h.hexdigest()
def main():
 i=json.loads((D/'index.json').read_text());assert not i['executed'] and i['workers']==[];assert sha(D/'manifest.json')==i['manifest_sha256'];assert sha(D/'prepared-source.tar.gz')==i['prepared_source_archive_sha256'];m=json.loads((D/'manifest.json').read_text())
 with tarfile.open(D/'prepared-source.tar.gz') as t:
  f=t.extractfile('FROZEN.json').read();assert hashlib.sha256(f).hexdigest()==i['FROZEN_sha256']
  for rel,h in json.loads(f)['files'].items():assert hashlib.sha256(t.extractfile(rel).read()).hexdigest()==h,rel
 for p,h in m['references'].items():assert sha(Path(p))==h,p
 assert m['candidate_ref']=='e6b78dd3090c4dea737e907976f8f298d6612155';assert len(m['runs'])==2 and not m['build_command_executed'];assert m['build_command'].count('-GTX_MATRIX_SCRATCH=1')==1
 for run in m['runs']:assert not run['command_executed'] and run['expect_raw_records_byte_identical'] and run['expect_log_byte_identical']
 print('MATRIX_SCRATCH_FULLTRACE_PREP_PASS: 15 source files,18 external/control references,2 unexecuted commands')
if __name__=='__main__':main()
