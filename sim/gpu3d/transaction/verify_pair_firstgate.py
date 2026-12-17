"""Read-only verify combined actualnumeric/realdecoder firstgate; no compiler/model run."""
import json,tarfile
from pathlib import Path
from package_pair_firstgate import O,sha,examine

def main():
 idx=json.loads((O/'evidence-index.json').read_text());assert sha((O/'evidence.tar.gz').read_bytes())==idx['archive_sha256']
 with tarfile.open(O/'evidence.tar.gz') as t:
  members=t.getmembers();assert len(members)==len(idx['files'])
  for m in members:assert m.isfile() and not Path(m.name).is_absolute() and '..' not in Path(m.name).parts
  data={m.name:t.extractfile(m).read() for m in members}
 assert set(data)==set(idx['files'])
 for n,b in data.items():assert sha(b)==idx['files'][n]['sha256'] and len(b)==idx['files'][n]['bytes']
 assert examine(data)==json.loads((O/'result.json').read_text());print(json.dumps({'PASS':True,'files':len(data),'model_executions':0}))
if __name__=='__main__':main()
