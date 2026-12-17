"""Freeze qualified-d011 actualpairedMAC numeric/fault +realdecoder bounded firstgate."""
from pathlib import Path
import json,hashlib,tarfile,gzip,io,re
R=Path(__file__).resolve().parents[3];O=R/'docs/results/gx-public-driver-review-20261116/paired-mac-firstgate'
PACKETS={'oracle':'pair-speed-d011-pin-01','numeric-source':'pair-numeric-d011-source-01','numeric-run':'pair-numeric-d011-run-01','decoder-source':'pair-decoder-source-01','decoder-run':'pair-decoder-run-01'}
def sha(b):return hashlib.sha256(b).hexdigest()
def examine(data):
 for label in ['oracle','numeric-source','decoder-source']:
  f=json.loads(data[label+'/FROZEN.json'])['files'];assert all(sha(data[label+'/'+n])==h for n,h in f.items()),label
 control=data['numeric-source/gx_math_d011.sv'].decode().replace('module gx_math_d011 #(','module gx_math #(');assert control.encode()==data['oracle/control/sim/gpu3d/transaction/gx_math.sv']
 assert data['numeric-source/candidate/sim/gpu3d/transaction/gx_math.sv']==data['decoder-source/candidate/sim/gpu3d/transaction/gx_math.sv']
 source=json.loads(data['decoder-source/manifest.json'])
 for row in source['files']:
  rel=row['path'];assert data['decoder-source/control/'+rel]==data['oracle/control/'+rel]
  assert sha(data['decoder-source/control/'+rel])==row['control'] and sha(data['decoder-source/candidate/'+rel])==row['candidate']
 rows=json.loads(data['numeric-run/results.json']);assert [x['name'] for x in rows]==['normal','tags','ports','precision']
 for row in rows:
  n=row['name'];assert data['numeric-run/'+n+'-numeric.log'].decode()==row['output'];assert sha(data['numeric-run/'+n+'/Vtb_pair_numeric'])==json.loads(data['numeric-run/'+n+'.binary.json'])['sha256'];assert json.loads(data['numeric-run/'+n+'-build.exit.json'])['exit']==0
  if n=='normal':assert row['exit']==0 and 'pairs=192 sequential_math_clocks=3840 paired_math_clocks=2304 BportChecks=3648' in row['output']
  else:assert row['exit']!=0 and 'PAIR_NUMERIC mismatch' in row['output']
 expected=data['old58c-normal.records'].decode().splitlines();current=data['numeric-run/normal.records'].decode().splitlines();assert len(current)==len(expected)==192 and all(x.split()[3:22]==y.split()[3:22] for x,y in zip(expected,current))
 for label in ['control','candidate']:assert sha(data['decoder-run/'+label+'/Vgpu3d_geom_transaction'])==json.loads(data['decoder-run/'+label+'.binary.json'])['sha256']
 dec=json.loads(data['decoder-run/results.json']);assert len(dec)==10;accepted=[];jobs=0
 for fixture in source['proposed_fixtures']:
  a=next(x for x in dec if x['fixture']==fixture['file'] and x['variant']=='control');b=next(x for x in dec if x['fixture']==fixture['file'] and x['variant']=='candidate');n=fixture['file'].replace('.bin','');assert a['exit']==b['exit']==0 and 'differ=0' in a['result'] and 'differ=0' in b['result']
  assert data['decoder-run/control-'+n+'.records']==data['decoder-run/candidate-'+n+'.records'];assert sha(data['decoder-run/candidate-'+n+'.records'])==b['records_sha256']
  def fields(row):return {k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',row['result'])}
  ac=fields(a);bc=fields(b);assert ac['entries']==bc['entries'] and ac['frames']==bc['frames'];jobs+=b['producer_math_clocks'];accepted.append({'fixture':fixture['file'],'control':ac,'candidate':bc,'producer_math_clocks':b['producer_math_clocks'],'raw_records_and_sort_exact':True})
 assert jobs==384
 assert accepted[0]['control']['cycles']==14012 and accepted[0]['candidate']['cycles']==13985
 return {'PASS':True,'scope':__doc__,'cost_control':'Qualifiedd011f5c01/9361.0ALM/42uniqueM10K/19DSP/+8operandMLAB; no rejected58c44RAMinheritance','numeric_pairs':192,'sequential_math_clocks':3840,'paired_math_clocks':2304,'math_clocks_per_pair':[20,12],'lighting_Bport_response_checks':3648,'expected_old58c_numeric_fields_equal_no_rerun':True,'actual_functional_faults_caught':['retirementgroup tag','texture coefficient port','signedTCprecision'],'real_decoder':accepted,'actual_decoder_pairs':32,'practical_result':'Syntheticpairfixture total -27clocks only; others fallback/no pairs, same times. No40%wholeengine/DS/publicspeed claim.','limits':['Numericcoefficientloading usesOPERAND_PAGES0 inboth; realdecoder usesqualifiedPAGES1/PRIM_POOL1/PREFETCH0/STACK4/FIN2/SHARE0','Publicmodel andother12RTLsourcefiles byteexactd011; e_pop/e_avail definition unchanged. Public IRQ/DMA cycle-waveform identity NOTmeasured here','Onlysyntheticboundedfixtures, no game/fullspeedtrace/native; sourceFF8/1000grossALM/1280FF/0newRAMDSP caps notcostcredit','Context2695/2696rejected, no morecontextrepair/runtime; actualf6overlaysUNRUN andoriginal58cfull4HOLD']}
def main():
 assert not O.exists();data={}
 for label,folder in PACKETS.items():
  root=R/'build/gxburst-dma'/folder
  for p in root.rglob('*'):
   if not p.is_file():continue
   rel=p.relative_to(root)
   if label.endswith('-run') and len(rel.parts)>1 and rel.parts[0] in ['normal','tags','ports','precision','control','candidate'] and p.name not in ['Vtb_pair_numeric','Vgpu3d_geom_transaction']:continue
   data[label+'/'+str(rel)]=p.read_bytes()
 data['old58c-normal.records']=(R/'build/gxburst-dma/pair-numeric-run-01/normal.records').read_bytes()
 data['resource/original-sparse-doc-cleanup.json']=(R/'build/gxburst-dma/original-sparse-doc-cleanup.json').read_bytes()
 external=json.loads((R/'build/gxburst-dma/compute-AB-engine-02/manifest.json').read_text())['external'];assert all(sha(Path(p).read_bytes())==h for p,h in external.items());data['external-oracle-hashes.json']=(json.dumps(external,indent=2)+'\n').encode()
 for n in ['prepare_pair_speed_oracle.py','prepare_pair_numeric.py','run_pair_numeric.py','prepare_pair_decoder.py','run_pair_decoder.py','pair_numeric.cpp','tb_pair_numeric.sv','package_pair_firstgate.py','verify_pair_firstgate.py']:data['helpers/'+n]=(R/'sim/gpu3d/transaction'/n).read_bytes()
 result=examine(data);O.mkdir(parents=True)
 with (O/'evidence.tar.gz').open('wb') as f:
  with gzip.GzipFile(fileobj=f,mode='wb',mtime=0) as gz:
   with tarfile.open(fileobj=gz,mode='w') as t:
    for n,b in sorted(data.items()):m=tarfile.TarInfo(n);m.size=len(b);m.mode=0o644;t.addfile(m,io.BytesIO(b))
 idx={'archive_sha256':sha((O/'evidence.tar.gz').read_bytes()),'files':{n:{'bytes':len(b),'sha256':sha(b)} for n,b in sorted(data.items())}};(O/'evidence-index.json').write_text(json.dumps(idx,indent=2)+'\n');(O/'result.json').write_text(json.dumps(result,indent=2)+'\n');print(json.dumps({'PASS':True,'files':len(data),'archive_bytes':(O/'evidence.tar.gz').stat().st_size}))
if __name__=='__main__':main()
