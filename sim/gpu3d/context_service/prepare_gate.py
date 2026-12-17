#!/usr/bin/env python3
from pathlib import Path
import hashlib,json,shutil,subprocess
W=Path(__file__).resolve().parents[3];B=W/'build/raster-context-service-34';C=B/'candidate';O=Path('/home/user/Git/NDS_Pocket-codex-raster-scheduled-banks/build/exact-factor/renderer-current');G=B/'gate';G.mkdir(exist_ok=True)
assert not(B/'source-FROZEN.json').exists(),'frozen source: do not overwrite'
h=lambda b:hashlib.sha256(b).hexdigest()
s=(O/'caller.sv').read_text();before=s;s=s.replace('module factor_caller #(','module context_caller #(',1).replace('.FACTOR_COMPACT(1)', '.CONTEXT_STORE(1)',1)
# Independent defaultOFF caller uses the new source but not its selected path.
a=s.index('logic ref_busy;');b=s.index('raster_original #',a)
decls=s[a:b].replace('ref_','off_')
a0=s.index('raster_original #');a1=s.index('\ngpu3d_raster #',a0)
orig=s[a0:a1];off=orig.replace('raster_original #(','gpu3d_raster #(.CONTEXT_STORE(0),',1).replace('ref_','off_').replace(' u_ref(',' u_off(')
s=s[:a]+decls+s[a:]
p=s.index('\n`ifndef ALTERA_RESERVED_QIS',s.index(' u_dut('));s=s[:p]+'\n'+off+'\n'+s[p:]
checks='''
 if({off_busy,off_frame_done,off_ps_line_req,off_ps_ready,off_tex_req,off_pal_req,off_px_valid,off_ll_ack,off_r_go,off_fp_act}!==
    {ref_busy,ref_frame_done,ref_ps_line_req,ref_ps_ready,ref_tex_req,ref_pal_req,ref_px_valid,ref_ll_ack,ref_r_go,ref_fp_act})$fatal(1,"CONTEXT_DEFAULT_OFF control");
 if((ref_ps_line_req&&off_ps_line_y!==ref_ps_line_y)||(ref_tex_req&&off_tex_addr!==ref_tex_addr)||
    (ref_pal_req&&off_pal_addr!==ref_pal_addr)||(ref_px_valid&&{off_px_x,off_px_y,off_px_color}!=={ref_px_x,ref_px_y,ref_px_color}))$fatal(1,"CONTEXT_DEFAULT_OFF observable");
 if(u_ref.adv!==u_off.adv||u_ref.fe_wr!==u_off.fe_wr||(u_ref.fe_wr&&u_ref.fe_desc!==u_off.fe_desc)||
    u_ref.pxt_we!==u_off.pxt_we||(u_ref.pxt_we&&u_ref.pxt_wdata!==u_off.pxt_wdata)||
    u_ref.pxb_we!==u_off.pxb_we||(u_ref.pxb_we&&u_ref.pxb_wdata!==u_off.pxb_wdata))$fatal(1,"CONTEXT_DEFAULT_OFF actual_write");
'''
s=s.replace(' cycles++;pixels+=px_valid;spans+=u_ref.fe_wr;',' cycles++;pixels+=px_valid;spans+=u_ref.fe_wr;'+checks,1)
s=s.replace('FACTOR_CALLER','CONTEXT_CALLER').replace('FACTOR_MITER','CONTEXT_MITER')
(G/'caller.sv').write_text(s)
driver=(O/'driver.cpp').read_text().replace('Vfactor_caller','Vcontext_caller').replace('FACTOR_CALLER','CONTEXT_CALLER');(G/'driver.cpp').write_text(driver)
for n in ['derive.cpp']:(G/n).write_bytes((O/n).read_bytes())
for n in ['scene.h','scenes.cpp']:(G/n).write_bytes((O.parents[2]/'sim/gpu3d'/n).read_bytes())
profile=json.loads(Path('/home/user/Git/NDS_Pocket/docs/results/raster-factor-native-20261116/current-profile.json').read_text())
(G/'profile.json').write_text(json.dumps(profile,indent=2)+'\n')
(B/'gate-adaptation.json').write_text(json.dumps(dict(source_fixture=str(O),old_caller=h(before.encode()),old_driver=h((O/'driver.cpp').read_bytes()),old_derive=h((O/'derive.cpp').read_bytes()),scenes=h((G/'scenes.cpp').read_bytes()),program='63 retained builtin scenes, same latency23/seed61f370+index, same3 warm-reset windows; driveronly class/outputlabel rename',new_observers='IndependentdefaultOFF fullrenderer, enabledold/new existingpixel/control/adv/span/actualwrite/final gates; newleafdate/conflict assertions and realaddr/owner/dropwrite mutations',profile=profile),indent=2)+'\n')
sv=[C/n for n in ['gpu3d_pkg.sv','gpu3d_ram.sv','gpu3d_div4.sv','gpu3d_edge.sv','gpu3d_front.sv','front_original.sv','gpu3d_fpass.sv','gpu3d_context_service.sv','gpu3d_raster.sv','raster_original.sv']]+[G/'caller.sv']
V='build/tools/oss-cad-suite/bin/verilator'
cmd=[V,'--lint-only','--assert','-Wno-fatal','--top-module','context_caller',*['-G'+k+'='+str(v)for k,v in profile.items()],*map(str,sv)]
(G/'lint-command.json').write_text(json.dumps(cmd,indent=2)+'\n');r=subprocess.run(cmd,capture_output=True,text=True);(G/'lint.log').write_text(r.stdout+r.stderr);print('lint',r.returncode,(r.stdout+r.stderr)[-3000:]);assert r.returncode==0
