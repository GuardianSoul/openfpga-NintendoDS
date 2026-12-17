"""Freeze source-qualified passive exact03ff observer overlay; never build/run."""
from pathlib import Path
import hashlib,json,re,subprocess,tarfile
R=Path(__file__).resolve().parents[3];M=Path('/home/user/Git/NDS_Pocket');O=R/'build/gxburst-dma/posted-gx-observer-228';D=R/'docs/results/gx-public-driver-review-20261116/posted-gx-observer';REF='03ff891e89b6474e54d1905f2a727a474795d570'
def sha(b):return hashlib.sha256(b).hexdigest()
def main():
 O.mkdir(exist_ok=True);assert not any(O.iterdir());D.mkdir(exist_ok=True);fpath=M/'docs/results/gx-production-fullcore-build-20261116/source-FROZEN.json';f=json.loads(fpath.read_text());assert len(f['files'])==137
 assert [x for x in f['command']if x.startswith('+define+TB_CORE_PARAMS=')]==['+define+TB_CORE_PARAMS=, .GX_TRANSACTION(1)']
 # Verify every actual compiled input, without compiler, evaluator or model.
 source={}
 for rel,want in f['files'].items():
  b=subprocess.check_output(['git','show',REF+':'+rel],cwd=M);assert sha(b)==want,rel;source[rel]=b.decode()
 base=source['sim/pocket_ds/tb_ds_pocket.sv'];assert base.count('\nendmodule')==1
 include='\n    `include "gx_posted_observer.svh"\n';at=base.rindex('\nendmodule');overlay=base[:at]+include+base[at:];assert overlay.replace(include,'',1)==base
 obs=(R/'sim/pocket_ds/observers/gx_posted_observer.svh').read_text()
 assert not re.search(r'\b(force|release|assert|assume|cover|wait)\s*\(',obs)
 assert not re.search(r'\$(finish|fatal|stop|readmem\w*|fopen|fwrite|urandom|random)\b',obs)
 # Explicitly reject hierarchical writes while allowing comparisons and reads.
 assert not re.search(r'\bdut(?:\.\w+)+(?:\[[^]]+\])*\s*(?:=(?!=)|<=(?!=)|\+\+|--)',obs)
 assert set(re.findall(r'\$[A-Za-z][\w$]*',obs))=={'$test$plusargs','$display'}
 # Parent instance chain and declarations qualify every hierarchical read.
 parent_checks=[('rtl/pocket/core_top_ds.sv',r'\bnds_top\b[\s\S]*?\bds\s*\('),('rtl/ds/nds_top.sv',r'\bnds_fabric\b[\s\S]*?\bu_fab\s*\('),('rtl/ds/nds_top.sv',r'\bnds_sys\b[\s\S]*?\bu_sys\s*\('),('rtl/sys/nds_sys.sv',r'\bsys_dma\b[\s\S]*?\bu_dma\s*\('),('rtl/ds/nds_top.sv',r'\bbegin\s*:\s*g_3d\b'),('rtl/ds/nds_top.sv',r'\bnds_gpu3d\b[\s\S]*?\bu_gpu3d\s*\('),('rtl/ds/nds_gpu3d.sv',r'\bgpu3d_geom\b[\s\S]*?\bu_geom\s*\('),('rtl/gpu3d/gpu3d_geom.sv',r'\bgpu3d_gxfront\b[\s\S]*?\bu_front\s*\('),('rtl/gpu3d/gpu3d_gxfront.sv',r'\bbegin\s*:\s*g_spill\b')]
 for rel,pat in parent_checks:assert re.search(pat,source[rel]),(rel,pat)
 prefix=[('dut.ds.g_3d.u_gpu3d.u_geom.u_front.g_spill.','rtl/gpu3d/gpu3d_gxfront.sv'),('dut.ds.g_3d.u_gpu3d.u_geom.u_front.','rtl/gpu3d/gpu3d_gxfront.sv'),('dut.ds.g_3d.u_gpu3d.','rtl/ds/nds_gpu3d.sv'),('dut.ds.u_sys.u_dma.','rtl/sys/sys_dma.sv'),('dut.ds.u_fab.','rtl/ds/nds_fabric.sv'),('dut.ds.','rtl/ds/nds_top.sv'),('dut.','rtl/pocket/core_top_ds.sv')]
 bindings=[]
 for path in sorted(set(re.findall(r'\bdut(?:\.\w+)+',obs))):
  pre,rel=next((pre,rel)for pre,rel in prefix if path.startswith(pre));symbol=path[len(pre):];assert '.' not in symbol,path
  lines=[(n,l.strip())for n,l in enumerate(source[rel].splitlines(),1)if re.match(r'\s*(?:wire|logic|input|output|bit|integer|st_t|tgt_t|est_t)\b',l)and re.search(r'\b'+re.escape(symbol)+r'\b',l)]
  assert lines,path;n,line=lines[0];bindings.append(dict(read_path=path,source=rel,symbol=symbol,line=n,declaration=line,source_sha256=f['files'][rel]))
 assert re.search(r'\binteger\b[^;]*\bv_frames\s*=',base)
 assert 'S_IDLE, S_GO, S_RAM, S_MAIN, S_FILL, S_WAIT, S_DONE, S_FR' in source['rtl/ds/nds_fabric.sv']
 assert 'T_NONE, T_MAIN, T_SWRAM, T_WRAM7, T_BIOS9, T_BIOS7, T_BOOT, T_IO' in source['rtl/ds/nds_fabric.sv']
 assert 'E_IDLE, E_RCNT, E_RSD, E_SETUP, E_MRD, E_MWR, E_SAVE' in source['rtl/sys/sys_dma.sv']
 p=O/'overlay/sim/pocket_ds';p.mkdir(parents=True);(p/'tb_ds_pocket.sv').write_text(overlay);(p/'gx_posted_observer.svh').write_text(obs);(O/'before-tb.sv').write_text(base)
 aliases={n:' '.join(v.split())for n,v in re.findall(r'wire\s+(gxf_\w+)\s*=\s*([^;]+);',obs)}
 schema=dict(fabric_states=['S_IDLE','S_GO','S_RAM','S_MAIN','S_FILL','S_WAIT','S_DONE','S_FR'],producer_states=['E_IDLE','E_RCNT','E_RSD','E_SETUP','E_MRD','E_MWR','E_SAVE'],fast_GO_disjoint=['source_hit_decision','source_miss_decision','posted_MAIN_write_block','posted_GX_wait','posted_GX_accept','other_GO'],blocked_post_release_resident={'0':'release0/resident0','1':'release0/resident1','2':'release1/resident0','3':'release1/resident1'},overlaps=['pregrant_fabric_busy','pregrant_sound_side_busy','pregrant_read_ahead_busy','pregrant_pace_hold','blockedpost_bridge_busy','blockedpost_front_wait','blockedpost_busy_and_wait','blockedpost_bridge_request','blockedpost_bridge_is_posted','blockedpost_bridge_is_read','blockedpost_front_GXstall','blockedpost_spill_full','blockedpost_entry_pop','post_accept_event','global_bridge_busy_and_wait','global_bridge_busy'])
 (O/'schema.json').write_text(json.dumps(schema,indent=2)+'\n')
 manifest=dict(scope=__doc__,source=REF,compiled137_before=f['files'],actual_build_manifest_sha256=sha(fpath.read_bytes()),actual_build_command=f['command'],overlay_include=include,overlay_tb_sha256=sha(overlay.encode()),observer_sha256=sha(obs.encode()),bindings=bindings,predicates=aliases,schema=schema,build_delta='Root reuses exact frozen137-source closure and original profile; substitute ONLY TB overlay; add include directory overlay/sim/pocket_ds. No new DUT source/define/parameter/clock/input/oracle.',runtime_delta='Only +gxfeedprof enables new log; existing +mrprof and original inputs/oracles unchanged. Root owns compile/run allocation afterreview.',sampling='Pre-NBA SYS, flush-before-count at sampledvideo change, metadata survives frameboundary; finalpartialwindow printed. Spans charged to endpoint frame; carryflags+timestamps expose straddles.',qualification='Static source/hash/binding/read-only/reversal checks only. NO compiler/lint/model/runtime. Root must validate hierarchy and zero partition deltas and complete18row/status/timer/physical equivalence before causal use.',allocation='No unit machine/worker/build/run/baseline/config change; Raster owns physicalmemory')
 (O/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n');(O/'FROZEN.json').write_text(json.dumps(dict(files={str(p.relative_to(O)):sha(p.read_bytes())for p in O.rglob('*')if p.is_file()}),indent=2)+'\n')
 files=[p for p in O.rglob('*') if p.is_file()]+[R/'sim/pocket_ds/observers/gx_posted_observer.svh',Path(__file__)]
 with tarfile.open(D/'overlay.tar.gz','w:gz') as t:
  for p in files:t.add(p,arcname=str(p.relative_to(R)),recursive=False)
 (D/'index.json').write_text(json.dumps(dict(archive_sha256=sha((D/'overlay.tar.gz').read_bytes()),files={str(p.relative_to(R)):dict(sha256=sha(p.read_bytes()),bytes=p.stat().st_size)for p in files}),indent=2)+'\n');(D/'manifest.json').write_bytes((O/'manifest.json').read_bytes());print(json.dumps(dict(PASS=True,compiled_inputs_verified=137,hierarchical_read_bindings=len(bindings),DUT_writes=0,builds=0,runs=0)))
if __name__=='__main__':main()
