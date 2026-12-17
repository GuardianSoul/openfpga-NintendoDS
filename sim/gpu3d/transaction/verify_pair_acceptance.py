"""Read-only archive/provenance/semantic/reset verification; no model execution."""
from pathlib import Path
import json,tarfile,hashlib
R=Path(__file__).resolve().parents[3];O=R/'docs/results/gx-public-driver-review-20261116/paired-mac-acceptance'
def main():
 idx=json.loads((O/'evidence-index.json').read_text());archive=O/'evidence.tar.gz';h=lambda x:hashlib.sha256(x).hexdigest();assert h(archive.read_bytes())==idx['archive_sha256']
 with tarfile.open(archive) as t:data={m.name:t.extractfile(m).read() for m in t.getmembers()}
 assert set(data)==set(idx['files'])
 for n,v in idx['files'].items():assert len(data[n])==v['bytes'] and h(data[n])==v['sha256'],n
 j=lambda n:json.loads(data[n]);m=j('pair-traces-run-01/manifest.json');assert h(data['pair-traces-run-01/manifest.original.json'])==m['original_manifest_sha256'];assert h(data['paired-firstgate.ELF'])==m['elf_sha256']
 for row in m['runs']:
  n=row['name'];assert row['command']==j('pair-traces-run-01/'+n+'.command.json');assert row['command'][0]==m['elf'];assert data['pair-traces-run-01/'+n+'.records']==data['retained-d011-controls/'+n+'.records'];assert h(data['retained-d011-controls/'+n+'.records'])==row['control']['sha256']
 goals=j('pair-reset-run-01/results.json');assert [r['goal'] for r in goals]==[101,104,107,110]
 for r in goals:assert r['exit']==0 and r['reset_hit'] and r['raw_records_sort_exact'] and 'differ=0' in r['result'];assert f"RESET_PASS actual_phase={r['goal']} ".encode() in data[f"pair-reset-run-01/{r['goal']}.log"]
 for r in goals:assert data[f"pair-reset-run-01/{r['goal']}.records"]==data['retained-d011-controls/pair-sensitive.records']
 assert data['paired-firstgate.ELF'][:4]==data['pair-reset.ELF'][:4]==b'\x7fELF';print(json.dumps({'PASS':True,'files':len(data),'ELFs':2,'model_executions':0}))
if __name__=='__main__':main()
