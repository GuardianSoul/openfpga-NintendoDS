"""Read-only verification of committed bounded FE context archive; no model/ELF run."""
from pathlib import Path
import json,tarfile
from package_fe_context_pair import examine,sha,O

def main(directory=O):
 index=json.loads((directory/'evidence-index.json').read_text())
 assert sha((directory/'evidence.tar.gz').read_bytes())==index['archive_sha256']
 with tarfile.open(directory/'evidence.tar.gz') as t:
  members=t.getmembers();assert len(members)==len(index['files'])
  for m in members:assert m.isfile() and not Path(m.name).is_absolute() and '..' not in Path(m.name).parts
  data={m.name:t.extractfile(m).read() for m in members}
 assert set(data)==set(index['files'])
 for n,b in data.items():assert len(b)==index['files'][n]['bytes'] and sha(b)==index['files'][n]['sha256']
 assert examine(data)==json.loads((directory/'result.json').read_text())
 print(json.dumps({'PASS':True,'archive_files':len(data),'model_or_ELF_executions':0,'archive_sha256':index['archive_sha256']}))
if __name__=='__main__':main()
